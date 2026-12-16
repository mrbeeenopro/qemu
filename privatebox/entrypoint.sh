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
QMP_PORT="${QMP_PORT:-45456}"
USE_BALLOON="${USE_BALLOON:-1}"
BALLOON_POLL_INTERVAL="${BALLOON_POLL_INTERVAL:-5}"
BALLOON_RECLAIM="${BALLOON_RECLAIM:-0}"
BALLOON_RECLAIM_INTERVAL="${BALLOON_RECLAIM_INTERVAL:-30}"

echo -e "${GREEN}[+] Network Configuration:${NC}"
echo -e " ↳ QEMU VNC : ${YELLOW}1 → ${VNC_PORT}${NC}"
echo -e " ↳ QEMU VNC WS: ${YELLOW}0.0.0.0:${NOVNC_PORT}${NC}"
echo -e " ↳ Control  : ${YELLOW}127.0.0.1:${MONITOR_PORT}${NC}"
echo -e " ↳ Console  : ${YELLOW}127.0.0.1:${CMD_MONITOR_PORT} (QEMU HMP)${NC}"
if [ "${USE_BALLOON}" = "1" ]; then
    if [ "${BALLOON_RECLAIM}" = "1" ]; then
        echo -e " ↳ Balloon  : ${YELLOW}virtio-balloon-pci (free-page-reporting=on, reclaim=1, QMP 127.0.0.1:${QMP_PORT})${NC}"
    else
        echo -e " ↳ Balloon  : ${YELLOW}virtio-balloon-pci (free-page-reporting=on, reclaim=0)${NC}"
    fi
else
    echo -e " ↳ Balloon  : ${YELLOW}disabled${NC}"
fi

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

# Enable KSM page deduplication (zero pages + identical guest pages) unless explicitly configured.
if [[ "$MODIFIED_STARTUP" =~ -machine[[:space:]]+ ]] && [[ ! "$MODIFIED_STARTUP" =~ mem-merge= ]]; then
    MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E "s/(-machine[[:space:]]+[^[:space:]\"']+)/\1,mem-merge=on/g")
fi

# Enable periodic qcow2 L2 metadata cache cleanup so idle disk cache returns to host.
if [[ "$MODIFIED_STARTUP" =~ l2-cache-size= ]] && [[ ! "$MODIFIED_STARTUP" =~ cache-clean-interval= ]]; then
    MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E "s/(l2-cache-size=[^[:space:],\"']+)/\1,cache-clean-interval=300/g")
fi

# Inject virtio-balloon-pci + QMP socket automatically for dynamic host RAM reclamation.
if [ "${USE_BALLOON}" = "1" ]; then
    if [[ ! "$MODIFIED_STARTUP" =~ virtio-balloon ]]; then
        MODIFIED_STARTUP="${MODIFIED_STARTUP} -device virtio-balloon-pci,id=balloon0,free-page-reporting=on,deflate-on-oom=on,guest-stats-polling-interval=${BALLOON_POLL_INTERVAL}"
    fi
    if [ "${BALLOON_RECLAIM}" = "1" ] && [[ ! "$MODIFIED_STARTUP" =~ (^|[[:space:]])-qmp([[:space:]]|$) ]]; then
        MODIFIED_STARTUP="${MODIFIED_STARTUP} -qmp tcp:127.0.0.1:${QMP_PORT},server=on,wait=off"
    fi
fi

# Exec into QEMU in the final subshell stage so QEMU_PID tracks qemu-system-* directly.
MODIFIED_STARTUP=$(printf '%s\n' "${MODIFIED_STARTUP}" | sed -E 's/(^|&&[[:space:]]*)qemu-system-/\1exec qemu-system-/')

echo -e "${CYAN}[+] QEMU Command:${NC}"
echo -e "${YELLOW}${MODIFIED_STARTUP}${NC}"

QEMU_PID=""
SERIAL_PID=""
BALLOON_PID=""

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

qmp_call() {
    printf '{"execute":"qmp_capabilities"}\n%s\n' "$1" \
        | nc -N -w 2 127.0.0.1 "${QMP_PORT}" 2>/dev/null \
        || true
}

json_u64() {
    local key="$1"
    local input="$2"
    local val
    val=$(printf '%s\n' "$input" | sed -nE "s/.*\"${key}\":[[:space:]]*([0-9]+).*/\1/p" | head -n 1)
    # Reject missing, UINT64_MAX (unset QMP stat), or >=19-digit numbers to prevent Bash signed 64-bit overflow.
    if [ -z "$val" ] || [ "$val" = "18446744073709551615" ] || [ "${#val}" -ge 19 ]; then
        return 0
    fi
    printf '%s' "$val"
}

qemu_rss_mb() {
    awk '/^VmRSS:/ {print int($2 / 1024); found=1; exit} END {if (!found) print 0}' "/proc/${QEMU_PID}/status" 2>/dev/null || echo 0
}

sleep_watching_qemu() {
    local remaining="$1"
    while [ "$remaining" -gt 0 ]; do
        kill -0 "${QEMU_PID}" 2>/dev/null || return 1
        if [ "$remaining" -ge 2 ]; then
            sleep 2
            remaining=$((remaining - 2))
        else
            sleep "$remaining"
            remaining=0
        fi
    done
    kill -0 "${QEMU_PID}" 2>/dev/null
}

balloon_reclaim_loop() {
    local ready=0
    for _ in $(seq 1 60); do
        kill -0 "${QEMU_PID}" 2>/dev/null || return 0
        if nc -z 127.0.0.1 "${QMP_PORT}" 2>/dev/null; then
            ready=1
            break
        fi
        sleep 0.5
    done
    [ "$ready" -eq 1 ] || return 0

    if [ -r "/proc/${QEMU_PID}/cmdline" ] && tr '\0' ' ' < "/proc/${QEMU_PID}/cmdline" 2>/dev/null | grep -qE '(^|[[:space:]])-mem-prealloc([[:space:]]|$)'; then
        return 0
    fi

    local init_resp max_ram_bytes max_ram_mb
    init_resp=$(qmp_call '{"execute":"query-balloon"}')
    max_ram_bytes=$(json_u64 "actual" "$init_resp")
    if [ -z "$max_ram_bytes" ] || [ "$max_ram_bytes" -le 0 ]; then
        return 0
    fi
    max_ram_mb=$(( max_ram_bytes / 1048576 ))
    if [ "$max_ram_mb" -lt 512 ]; then
        return 0
    fi

    local headroom_mb=$(( max_ram_mb / 8 ))
    [ "$headroom_mb" -lt 128 ] && headroom_mb=128
    [ "$headroom_mb" -gt 512 ] && headroom_mb=512
    local min_target_mb=256
    local trigger_excess_mb=128

    sleep_watching_qemu 30 || return 0

    local backoff_mult=1
    local features_checked=0
    local failed_pulses=0
    local interval="${BALLOON_RECLAIM_INTERVAL}"
    case "$interval" in ''|*[!0-9]*) interval=30 ;; esac
    [ "$interval" -lt 5 ] && interval=5

    while kill -0 "${QEMU_PID}" 2>/dev/null; do
        local rss_mb
        rss_mb=$(qemu_rss_mb)
        if [ "$rss_mb" -gt $(( min_target_mb + trigger_excess_mb )) ]; then
            local stats_resp last_update actual_bytes actual_mb avail_bytes avail_mb active_mb target_mb
            stats_resp=$(qmp_call $'{"execute":"qom-get","arguments":{"path":"/machine/peripheral/balloon0","property":"guest-stats"}}\n{"execute":"query-balloon"}')
            last_update=$(json_u64 "last-update" "$stats_resp")
            actual_bytes=$(json_u64 "actual" "$stats_resp")

            if [ -n "$last_update" ] && [ "$last_update" -gt 0 ] && [ -n "$actual_bytes" ] && [ "$actual_bytes" -gt 0 ]; then
                if [ "$features_checked" -eq 0 ]; then
                    local virtio_resp guest_features
                    virtio_resp=$(qmp_call '{"execute":"x-query-virtio-status","arguments":{"path":"/machine/peripheral/balloon0/virtio-backend"}}')
                    guest_features=$(printf '%s\n' "$virtio_resp" | sed -nE 's/.*"guest-features":[[:space:]]*\{([^}]*)\}.*/\1/p' | head -n 1)
                    features_checked=1
                    if printf '%s\n' "$guest_features" | grep -q 'VIRTIO_BALLOON_F_REPORTING'; then
                        return 0
                    fi
                fi

                actual_mb=$(( actual_bytes / 1048576 ))
                if [ "$actual_mb" -ge $(( max_ram_mb - 16 )) ]; then
                    avail_bytes=$(json_u64 "stat-available-memory" "$stats_resp")
                    if [ -z "$avail_bytes" ]; then
                        avail_bytes=$(json_u64 "stat-free-memory" "$stats_resp")
                    fi

                    if [ -n "$avail_bytes" ]; then
                        avail_mb=$(( avail_bytes / 1048576 ))
                        active_mb=$(( actual_mb - avail_mb ))
                        [ "$active_mb" -lt 0 ] && active_mb=0

                        target_mb=$(( active_mb + headroom_mb ))
                        [ "$target_mb" -lt "$min_target_mb" ] && target_mb="$min_target_mb"
                        [ "$target_mb" -gt "$max_ram_mb" ] && target_mb="$max_ram_mb"

                        if [ "$rss_mb" -gt $(( target_mb + trigger_excess_mb )) ] && [ "$target_mb" -lt $(( max_ram_mb - 64 )) ]; then
                            local target_bytes=$(( target_mb * 1048576 ))
                            qmp_call "{\"execute\":\"balloon\",\"arguments\":{\"value\":${target_bytes}}}" >/dev/null

                            local cur_resp cur_bytes cur_mb
                            for _ in $(seq 1 8); do
                                kill -0 "${QEMU_PID}" 2>/dev/null || return 0
                                sleep 0.5
                                cur_resp=$(qmp_call '{"execute":"query-balloon"}')
                                cur_bytes=$(json_u64 "actual" "$cur_resp")
                                if [ -n "$cur_bytes" ] && [ "$cur_bytes" -gt 0 ]; then
                                    cur_mb=$(( cur_bytes / 1048576 ))
                                    [ "$cur_mb" -le $(( target_mb + 48 )) ] && break
                                fi
                            done

                            # Always restore guest visible capacity; freed pages stay unmapped on host until touched.
                            qmp_call "{\"execute\":\"balloon\",\"arguments\":{\"value\":${max_ram_bytes}}}" >/dev/null

                            sleep_watching_qemu 12 || return 0
                            local rss_after
                            rss_after=$(qemu_rss_mb)
                            if [ "$rss_after" -lt $(( rss_mb - 64 )) ]; then
                                backoff_mult=1
                                failed_pulses=0
                            else
                                failed_pulses=$(( failed_pulses + 1 ))
                                if [ "$failed_pulses" -ge 3 ]; then
                                    return 0
                                fi
                                backoff_mult=$(( backoff_mult * 2 ))
                                [ "$backoff_mult" -gt 10 ] && backoff_mult=10
                            fi
                        fi
                    fi
                fi
            fi
        fi

        sleep_watching_qemu $(( interval * backoff_mult )) || return 0
    done
}

cleanup_helpers() {
    [ -n "${SERIAL_PID}" ] && kill "${SERIAL_PID}" 2>/dev/null || true
    [ -n "${BALLOON_PID}" ] && kill "${BALLOON_PID}" 2>/dev/null || true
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
if [ "${USE_BALLOON}" = "1" ] && [ "${BALLOON_RECLAIM}" = "1" ]; then
    balloon_reclaim_loop < /dev/null &
    BALLOON_PID=$!
fi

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
