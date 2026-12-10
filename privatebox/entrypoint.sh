#!/bin/bash

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${GREEN}[+] Initializing environment...${NC}"

cd /home/container || exit 1
export TMPDIR=/home/container/tmp
mkdir -p "$TMPDIR"

VNC_PORT="${VNC_PORT:-5901}"
NOVNC_PORT="${NOVNC_PORT:-${SERVER_PORT:-6080}}"
MONITOR_PORT="${MONITOR_PORT:-45454}"
CMD_MONITOR_PORT="${CMD_MONITOR_PORT:-45455}"

echo -e "${GREEN}[+] Network Configuration:${NC}"
echo -e " ↳ QEMU VNC : ${YELLOW}1 → ${VNC_PORT}${NC}"
echo -e " ↳ QEMU VNC WS: ${YELLOW}0.0.0.0:${NOVNC_PORT}${NC}"
echo -e " ↳ Control  : ${YELLOW}127.0.0.1:${MONITOR_PORT}${NC}"
echo -e " ↳ Console  : ${YELLOW}127.0.0.1:${CMD_MONITOR_PORT} (QEMU HMP)${NC}"

echo -e "${GREEN}[+] Preparing QEMU Startup...${NC}"

export FORWARD_PORTS="${FORWARD_PORTS//\$\{SERVER_PORT\}/$SERVER_PORT}"
export FORWARD_PORTS="${FORWARD_PORTS//\$SERVER_PORT/$SERVER_PORT}"

# Strip any TCP hostfwd rule bound to NOVNC_PORT so QEMU never conflicts with websockify.
if [ -n "${FORWARD_PORTS}" ] && [ -n "${NOVNC_PORT}" ]; then
    FILTERED_FORWARD_PORTS=""
    IFS=',' read -ra _FWD_PARTS <<< "${FORWARD_PORTS}"
    for _fwd in "${_FWD_PARTS[@]}"; do
        _fwd="${_fwd#"${_fwd%%[![:space:]]*}"}"
        _fwd="${_fwd%"${_fwd##*[![:space:]]}"}"
        [ -z "${_fwd}" ] && continue
        if [[ "${_fwd}" =~ ^hostfwd=tcp:[^:]*:${NOVNC_PORT}- ]]; then
            echo -e "${YELLOW}[!] Skipping TCP hostfwd '${_fwd}' because port ${NOVNC_PORT} is reserved for noVNC.${NC}"
            continue
        fi
        if [ -z "${FILTERED_FORWARD_PORTS}" ]; then
            FILTERED_FORWARD_PORTS="${_fwd}"
        else
            FILTERED_FORWARD_PORTS="${FILTERED_FORWARD_PORTS},${_fwd}"
        fi
    done
    export FORWARD_PORTS="${FILTERED_FORWARD_PORTS}"
fi

MODIFIED_STARTUP=$(printf '%s\n' "${STARTUP}" | sed -E 's/\{\{([^{}]+)\}\}/${\1}/g')

# Strip `< qemu_cmd.txt` and `-monitor stdio` so serial port stays view-only and QEMU commands go cleanly to TCP monitor.
MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E "s/[[:space:]]*<[[:space:]]*[\"']?(\.\/)?qemu_cmd\.txt[\"']?//g; s/[[:space:]]*-monitor[[:space:]]+stdio//g")

# Strip dangling comma after -netdev user,id=... or -net user when FORWARD_PORTS is empty.
MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E 's/(-netdev[[:space:]]+user,id=[^[:space:],]+),([[:space:]]|$)/\1\2/g; s/(-net[[:space:]]+user),([[:space:]]|$)/\1\2/g')

# Always use full 256K SeaBIOS (includes VirtIO-blk/scsi, AHCI, xHCI, NVMe support).
MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E 's/(-bios[[:space:]]+([^[:space:]]*\/)?)bios\.bin([[:space:]]|$)/\1bios-256k.bin\3/g')

# Ensure QEMU exposes native WebSocket VNC on NOVNC_PORT.
if [[ "$MODIFIED_STARTUP" =~ (^|[[:space:]])-vnc[[:space:]]+([^[:space:]]+) ]]; then
    if [[ ! "${BASH_REMATCH[2]}" =~ websocket= ]]; then
        MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E "s/((^|[[:space:]])-vnc[[:space:]]+[^[:space:]]+)/\1,websocket=${NOVNC_PORT}/")
    fi
else
    MODIFIED_STARTUP="${MODIFIED_STARTUP} -vnc 0.0.0.0:1,websocket=${NOVNC_PORT},password=on"
fi

# Map unix monitor socket (if present) to control TCP monitor.
MODIFIED_STARTUP="${MODIFIED_STARTUP//-monitor unix:qemu-monitor.sock,server,nowait/-monitor tcp:127.0.0.1:${MONITOR_PORT},server,nowait}"

if [[ ! "$MODIFIED_STARTUP" =~ 127\.0\.0\.1:${MONITOR_PORT} ]]; then
    MODIFIED_STARTUP="${MODIFIED_STARTUP} -monitor tcp:127.0.0.1:${MONITOR_PORT},server,nowait"
fi

if [[ ! "$MODIFIED_STARTUP" =~ 127\.0\.0\.1:${CMD_MONITOR_PORT} ]]; then
    MODIFIED_STARTUP="${MODIFIED_STARTUP} -monitor tcp:127.0.0.1:${CMD_MONITOR_PORT},server,nowait"
fi

SERIAL_PORT="${SERIAL_PORT:-53211}"
if [[ "$MODIFIED_STARTUP" =~ -serial[[:space:]]+tcp:[^[:space:]]*:([0-9]+) ]]; then
    SERIAL_PORT="${BASH_REMATCH[1]}"
elif [[ ! "$MODIFIED_STARTUP" =~ (^|[[:space:]])-serial([[:space:]]|$) ]]; then
    MODIFIED_STARTUP="${MODIFIED_STARTUP} -serial tcp:127.0.0.1:${SERIAL_PORT},server,nowait"
fi

# Exec into QEMU in the final subshell stage so QEMU_PID tracks qemu-system-* directly.
MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E 's/(^|&&[[:space:]]*)qemu-system-/\1exec qemu-system-/')

echo -e "${CYAN}[+] QEMU Command:${NC}"
echo -e "${YELLOW}${MODIFIED_STARTUP}${NC}"

QEMU_PID=""
SERIAL_PID=""

apply_vnc_password() {
    local pw=""
    if [ -s /home/container/vnc_raw_passwd.txt ]; then
        pw=$(head -n 1 /home/container/vnc_raw_passwd.txt | tr -d '\r\n')
    elif [ -s /home/container/qemu_cmd.txt ]; then
        pw=$(sed -n '2p' /home/container/qemu_cmd.txt | tr -d '\r\n')
    fi
    if [ -z "$pw" ]; then
        pw="${VNC_PASSWORD:-${ROOT_PASSWORD:-123456}}"
    fi

    local escaped_pw="${pw//\\/\\\\}"
    escaped_pw="${escaped_pw//\"/\\\"}"

    for _ in $(seq 1 50); do
        if nc -z 127.0.0.1 "${MONITOR_PORT}" 2>/dev/null; then
            printf 'set_password vnc "%s"\n' "${escaped_pw}" | nc -N -w 2 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1 \
                || printf 'set_password vnc "%s"\n' "${escaped_pw}" | nc -w 1 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1
            return 0
        fi
        sleep 0.2
    done
    echo -e "${YELLOW}[!] Timed out waiting for QEMU control monitor to set VNC password.${NC}"
}

stream_serial_readonly() {
    for _ in $(seq 1 50); do
        if nc -z 127.0.0.1 "${SERIAL_PORT}" 2>/dev/null; then
            break
        fi
        kill -0 "${QEMU_PID}" 2>/dev/null || return 0
        sleep 0.2
    done

    echo -e "${GREEN}[+] Serial Port connected (view-only, port ${SERIAL_PORT})...${NC}"
    while kill -0 "${QEMU_PID}" 2>/dev/null; do
        # -d detaches nc from stdin so container input NEVER enters guest serial console.
        nc -d 127.0.0.1 "${SERIAL_PORT}" < /dev/null 2>/dev/null || true
        kill -0 "${QEMU_PID}" 2>/dev/null || break
        sleep 1
    done
}

run_qemu_cmd() {
    local cmd="$1"
    cmd="${cmd%$'\r'}"
    cmd="${cmd#"${cmd%%[![:space:]]*}"}"
    cmd="${cmd%"${cmd##*[![:space:]]}"}"
    [ -z "$cmd" ] && return 0

    echo -e "${CYAN}[qemu-cmd] > ${cmd}${NC}"
    if ! nc -z 127.0.0.1 "${CMD_MONITOR_PORT}" 2>/dev/null; then
        echo -e "${YELLOW}[!] QEMU monitor not ready yet.${NC}"
        return 1
    fi

    local raw_out clean_out
    raw_out=$(printf '%s\n' "${cmd}" | nc -N -w 2 127.0.0.1 "${CMD_MONITOR_PORT}" 2>&1 || true)
    clean_out=$(printf '%s\n' "${raw_out}" \
        | tr -d '\r' \
        | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' \
        | grep -vE '^(QEMU [0-9]+\.[0-9]+.*monitor|\(qemu\)|$)' \
        || true)
    if [ -n "${clean_out}" ]; then
        printf '%s\n' "${clean_out}"
    fi
}

cleanup_helpers() {
    [ -n "${SERIAL_PID}" ] && kill "${SERIAL_PID}" 2>/dev/null || true
}

if [ -f /home/container/.lemem_stage_disk.sh ]; then
    bash /home/container/.lemem_stage_disk.sh || exit 1
fi

echo -e "${GREEN}[+] Starting vm in background...${NC}"
eval "${MODIFIED_STARTUP}" < /dev/null &
QEMU_PID=$!

apply_vnc_password < /dev/null &
stream_serial_readonly < /dev/null &
SERIAL_PID=$!

shutdown_vm() {
    echo -e "\n${YELLOW}[!] Received stop signal. Waiting for VM...${NC}"

    if command -v nc &> /dev/null; then
        printf 'system_powerdown\n' | nc -N -w 1 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1 \
            || printf 'system_powerdown\n' | nc -w 1 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1 || true
    fi

    echo -e "${GREEN}[+] Waiting for VM to gracefully shutdown...${NC}"
    local count=0
    while kill -0 "$QEMU_PID" 2>/dev/null; do
        sleep 2
        count=$((count + 2))
        if [ "$count" -ge 30 ]; then
            echo -e "${RED}[!] Shutdown timeout. Forcing stop...${NC}"
            kill -KILL "$QEMU_PID" 2>/dev/null || true
            break
        fi
    done
    cleanup_helpers
    echo -e "${GREEN}[+] Container stopped safely.${NC}"
    exit 0
}

reboot_vm() {
    echo -e "\n${CYAN}[!] Received reboot signal (SIGHUP). Sending system_reset to QEMU Monitor...${NC}"

    if command -v nc &> /dev/null; then
        printf 'system_reset\n' | nc -N -w 1 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1 \
            || printf 'system_reset\n' | nc -w 1 127.0.0.1 "${MONITOR_PORT}" >/dev/null 2>&1 || true
    fi

    echo -e "${GREEN}[+] VM reset command sent successfully.${NC}"
}

trap shutdown_vm SIGTERM SIGINT
trap reboot_vm SIGHUP

echo -e "${GREEN}[+] QEMU Monitor Console ready (serial output is view-only; typed commands run on QEMU monitor).${NC}"

# Read console commands line-by-line without blocking SIGTERM/SIGHUP traps or passing stdin to guest serial.
while kill -0 "$QEMU_PID" 2>/dev/null; do
    if IFS= read -r -t 1 cmd; then
        run_qemu_cmd "$cmd" || true
    else
        read_rc=$?
        # read -t timeout in bash returns >128 (142); anything <=128 means stdin reached EOF.
        if [ "$read_rc" -le 128 ]; then
            break
        fi
    fi
done

RC=0
while true; do
    wait "$QEMU_PID" 2>/dev/null
    RC=$?
    kill -0 "$QEMU_PID" 2>/dev/null || break
done
cleanup_helpers
exit "$RC"
