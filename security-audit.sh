#!/bin/bash
# Root cron orqali haftalik tekshiruv. Hech qanday topilma avtomatik tuzatilmaydi.
set -uo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
USER_FILE=/etc/apt-update-user.txt
REPORT_DIR=/var/log/apt-update-security

[ "$(id -u)" -eq 0 ] || { echo "Root huquqi kerak." >&2; exit 1; }
umask 077
mkdir -p "$REPORT_DIR" || exit 1
chmod 700 "$REPORT_DIR" || exit 1
exec 9>"$REPORT_DIR/audit.lock"
flock -n 9 || exit 0
report=$(mktemp "$REPORT_DIR/audit-$(date +%Y%m%d-%H%M%S)-XXXXXX.log") || exit 1

notify() {
    local title="$1" body="$2" user uid bus
    user=$(cat "$USER_FILE" 2>/dev/null || true)
    [[ "$user" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || return 0
    uid=$(id -u "$user" 2>/dev/null || true)
    [[ "$uid" =~ ^[0-9]+$ ]] || return 0
    bus="/run/user/$uid/bus"
    [ -S "$bus" ] || return 0
    sudo -u "$user" env DISPLAY=:0 DBUS_SESSION_BUS_ADDRESS="unix:path=$bus" \
        gdbus call --session --dest org.freedesktop.Notifications \
        --object-path /org/freedesktop/Notifications \
        --method org.freedesktop.Notifications.Notify \
        "APT xavfsizlik tekshiruvi" 0 "security-high" "$title" "$body" \
        "[]" "{}" 12000 >/dev/null 2>&1 || true
}

printf 'Tekshiruv boshlandi: %s\n' "$(date)" >> "$report"
notify "Xavfsizlik tekshiruvi boshlandi" "Tizim xavfsizligi tekshirilmoqda."
issues=0
failed=0
summary=""
work_dir=$(mktemp -d "$REPORT_DIR/.audit-work.XXXXXX") || exit 1
trap 'rm -rf -- "$work_dir"' EXIT
run_tool() {
    local label="$1" rc output state=""
    shift
    output="$work_dir/$label.log"
    printf '\n===== %s =====\n' "$label" >> "$report"
    if ! command -v "$1" >/dev/null 2>&1; then
        printf 'Vosita topilmadi: %s\n' "$1" >> "$report"
        failed=1
        summary+="$label: o‘rnatilmagan"$'\n'
        return
    fi
    "$@" > "$output" 2>&1
    rc=$?
    cat "$output" >> "$report"
    printf '\nChiqish kodi: %s\n' "$rc" >> "$report"
    case "$label" in
        ClamAV)
            if [ "$rc" -eq 1 ]; then state="zararli fayl alomati"; issues=1
            elif [ "$rc" -ne 0 ]; then state="tekshiruv xatosi"; failed=1; fi ;;
        AIDE)
            if [ "$rc" -ge 1 ] && [ "$rc" -le 7 ]; then state="fayl o‘zgarishi"; issues=1
            elif [ "$rc" -ne 0 ]; then state="tekshiruv xatosi yoki baza yo‘q"; failed=1; fi ;;
        rkhunter)
            if grep -Eiq '(^|[[:space:]])Warning:' "$output"; then state="ogohlantirish"; issues=1; fi
            if [ "$rc" -ne 0 ] && [ -z "$state" ]; then state="xato yoki noaniq natija"; failed=1; fi ;;
        Lynis)
            if grep -Eiq '\[[[:space:]]*WARNING[[:space:]]*\]|^[[:space:]]*Warning:' "$output"; then state="ogohlantirish"; issues=1; fi
            if [ "$rc" -ne 0 ]; then state="${state:+$state; }tekshiruv xatosi"; failed=1; fi ;;
        chkrootkit)
            if grep -Eq '(^|[[:space:]])INFECTED([[:space:]]|$)|^[[:space:]]*WARNING:' "$output"; then state="shubhali alomat"; issues=1; fi
            if [ "$rc" -ne 0 ]; then state="${state:+$state; }tekshiruv xatosi"; failed=1; fi ;;
    esac
    [ -z "$state" ] || summary+="$label: $state"$'\n'
}
run_tool Lynis lynis audit system --cronjob
run_tool chkrootkit chkrootkit
run_tool rkhunter rkhunter --check --skip-keypress --nocolors
# /home bilan chegaralanadi; boshqa fayl tizimlariga va simvolli havolalarga o'tmaydi.
# Virus bazasi clamav-freshclam tomonidan yangilanadi; fayllar o'chirilmaydi.
daily_db=""
for candidate in /var/lib/clamav/daily.cvd /var/lib/clamav/daily.cld; do
    if [ -f "$candidate" ] && { [ -z "$daily_db" ] || [ "$candidate" -nt "$daily_db" ]; }; then
        daily_db="$candidate"
    fi
done
if [ -z "$daily_db" ]; then
    summary+="ClamAV: virus bazasi topilmadi"$'\n'
    failed=1
elif [ -n "$(find "$daily_db" -mtime +2 -print 2>/dev/null)" ]; then
    summary+="ClamAV: virus bazasi 3 kundan eski; freshclam tekshirilsin"$'\n'
    issues=1
fi
run_tool ClamAV clamscan --recursive --infected --cross-fs=no --follow-dir-symlinks=0 --follow-file-symlinks=0 /home
# AIDE dastlabki ishonchli bazani administrator yaratgandan keyin ishlaydi.
if command -v aide.wrapper >/dev/null 2>&1; then
    run_tool AIDE aide.wrapper --check
else
    run_tool AIDE aide --check
fi
printf '\nTekshiruv tugadi: %s\n' "$(date)" >> "$report"
if [ -z "$summary" ]; then
    summary="Tanish ogohlantirish aniqlanmadi."$'\n'
fi
printf '\n===== Qisqa xulosa =====\n%s\n' "$summary" >> "$report"
if [ "$failed" -ne 0 ]; then
    title="Xavfsizlik auditi: tekshirish kerak"
elif [ "$issues" -ne 0 ]; then
    title="Xavfsizlik auditi: ogohlantirish"
else
    title="Xavfsizlik auditi yakunlandi"
fi
notify "$title" "${summary}Hisobot: $report"
# Hisobotlarda sezgir tizim ma'lumotlari bo'lishi mumkin.
find "$REPORT_DIR" -maxdepth 1 -type f -name 'audit-*.log' -mtime +90 -delete
