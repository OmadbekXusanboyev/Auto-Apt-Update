#!/bin/bash
# ============================================================
#  APT Update Notifier — Xavfsizlik tekshiruvi o'tkazilgan versiya
#  - APT + Flatpak + Snap yangilash
#  - Disk bo'sh joy tekshiruvi (yangilashdan oldin)
#  - Desktop notification (DBus orqali)
#  - Log tozalash: 5 kundan eski qatorlar avtomatik o'chiriladi
#  - systemd journal saqlash sozlamalarini o‘zgartirmaydi
#  - updatedb mavjud bo'lsa, locate bazasi kuniga bir marta yangilanadi
#  - Tarmoq qaytgach avtomatik tekshiradi; muvaffaqiyatli sessiyalar orasida 1 soat
#  - Monitor: notification tugmasini bosganda logni ochadi
#
#  ISHLATISH: bash main.sh   (sudo kerak emas)
# ============================================================

set -euo pipefail

# ─── RANGLAR ─────────────────────────────────────────────────
GREEN=$'\033[0;32m'; RED=$'\033[0;31m'; YELLOW=$'\033[1;33m'
CYAN=$'\033[0;36m'; NC=$'\033[0m'
BOLD=$'\033[1m'; DIM=$'\033[2m'
if [ ! -t 1 ] || [ -n "${NO_COLOR:-}" ]; then
    GREEN=''; RED=''; YELLOW=''; CYAN=''; NC=''; BOLD=''; DIM=''
fi
info()    { echo -e "${CYAN}[ℹ]${NC}  $*"; }
success() { echo -e "${GREEN}[✅]${NC} $*"; }
warning() { echo -e "${YELLOW}[⚠]${NC}  $*"; }
die()     { echo -e "${RED}[❌]${NC} $*" >&2; exit 1; }

banner() {
    printf '\n%s%s  ╭──────────────────────────────────────────────╮%s\n' "$BOLD" "$CYAN" "$NC"
    printf '%s%s  │  AUTO APT UPDATE                             │%s\n' "$BOLD" "$CYAN" "$NC"
    printf '%s  │  Yangilash · Disk nazorati · Xavfsizlik      │%s\n' "$CYAN" "$NC"
    printf '%s  ╰──────────────────────────────────────────────╯%s\n' "$CYAN" "$NC"
    printf '  %sTizimga xizmat ko‘rsatish o‘rnatilmoqda%s\n' "$DIM" "$NC"
}
step() { printf '\n%s%s  [%s/5] %s%s\n' "$BOLD" "$CYAN" "$1" "$2" "$NC"; }

# ─── LOADER (spinner) ─────────────────────────────────────────
_spin_pid=""
spinner_start() {
    local msg="$1"
    local progress_file="${2:-}"
    if [ ! -t 1 ]; then info "$msg"; return; fi
    local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    (
        local i=0 detail line width
        width=$(tput cols 2>/dev/null || printf '80')
        [[ "$width" =~ ^[0-9]+$ ]] || width=80
        (( width > 1 )) || width=80
        while true; do
            detail=""
            if [ -n "$progress_file" ] && [ -s "$progress_file" ]; then
                detail=$(tail -n 30 "$progress_file" | awk '
                    /^(Unpacking|Setting up|Preparing to unpack|Selecting previously unselected package|Get:)/ {line=$0}
                    END {gsub(/[[:cntrl:]]/, "", line); if (line != "") print line}')
            fi
            line="$msg${detail:+ · $detail}"
            printf '\r\033[2K%s%s%s  %s' "$CYAN" "${frames[$i]}" "$NC" "${line:0:width-4}"
            i=$(( (i+1) % ${#frames[@]} ))
            sleep 0.12
        done
    ) &
    _spin_pid=$!
    disown "$_spin_pid" 2>/dev/null || true
}

# APT chiqishi vaqtincha faylda saqlanadi; xato va ogohlantirishlar yashirilmaydi.
run_with_progress() {
    local label="$1" output rc
    shift
    output=$(mktemp "${TMPDIR:-/tmp}/apt-update-install.XXXXXX") || return 1
    spinner_start "$label" "$output"
    if "$@" >"$output" 2>&1; then
        spinner_stop
        success "$label — tayyor"
        if grep -E '^(W:|E:|Err:)' "$output"; then
            warning "Yuqoridagi APT ogohlantirishlarini tekshiring."
        fi
        rm -f -- "$output"
    else
        rc=$?
        spinner_stop
        warning "$label — xato (kod: $rc). Tafsilotlar:"
        cat "$output" >&2
        rm -f -- "$output"
        return "$rc"
    fi
}
spinner_stop() {
    [ -z "$_spin_pid" ] && return
    kill "$_spin_pid" 2>/dev/null || true
    wait "$_spin_pid" 2>/dev/null || true
    _spin_pid=""
    printf "\r\033[2K"
}

trap 'spinner_stop' EXIT

# ─── XAVFSIZLIK TEKSHIRUVLARI ────────────────────────────────

# [SEC-1] Root sifatida ishga tushirilmasin
# Sabab: root HOME=/root — monitor va autostart noto'g'ri joyga yoziladi
#        USER_FILE ga "root" saqlanib, cron notification yubora olmaydi
if [ "$(id -u)" -eq 0 ]; then
    die "Skriptni root sifatida ishga tushirmang!\nIshlatish: bash main.sh"
fi

# [SEC-2] sudo mavjudligini tekshirish
command -v sudo &>/dev/null || die "sudo topilmadi."

# ─── SOZLAMALAR ──────────────────────────────────────────────
DEFAULT_USER="$(whoami)"   # root emasligi yuqorida tekshirildi
MIN_FREE_DISK_MB=500
LOG_FILE="/var/log/apt-cron.log"
LOG_MAX_DAYS=30
SCRIPT_PATH="/usr/local/bin/apt-update-notify.sh"
SECURITY_SCRIPT_PATH="/usr/local/bin/apt-security-audit.sh"
SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SOURCE_DIR/security-audit.sh" ] || die "security-audit.sh topilmadi: $SOURCE_DIR"
USER_FILE="/etc/apt-update-user.txt"
MONITOR_SCRIPT="$HOME/.local/bin/apt-notify-monitor.sh"
AUTOSTART_DIR="$HOME/.config/autostart"
AUTOSTART_FILE="$AUTOSTART_DIR/apt-notify-monitor.desktop"

# [SEC-3] Foydalanuvchi nomi faqat xavfsiz belgilardan iborat bo'lsin
# Sabab: nom keyinchalik "sudo -u $user_name" ga beriladi
if [[ ! "$DEFAULT_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    die "Noto'g'ri foydalanuvchi nomi: '$DEFAULT_USER'"
fi

# ─── 1. ZARUR PAKETLARNI O'RNATISH ───────────────────────────
banner
step 1 "Kerakli paketlar"
info "Paketlar tekshirilmoqda..."
NEEDED_PKGS=(libnotify-bin dbus-x11 dbus-user-session gzip xterm lynis chkrootkit rkhunter clamav clamav-freshclam aide)
MISSING=()
for pkg in "${NEEDED_PKGS[@]}"; do
    dpkg -s "$pkg" &>/dev/null || MISSING+=("$pkg")
done
info "Davom etish uchun sudo ruxsati tekshiriladi."
sudo -v || die "sudo ruxsati olinmadi."
if [ ${#MISSING[@]} -gt 0 ]; then
    info "O‘rnatiladi: ${MISSING[*]}"
    run_with_progress "Paket ro‘yxati yangilanmoqda" sudo -n env LC_ALL=C apt-get update -qq
    run_with_progress "Paketlar o‘rnatilmoqda" sudo -n env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 install -y "${MISSING[@]}" -qq
fi
success "Paketlar tayyor."
if command -v systemctl &>/dev/null && [ -d /run/systemd/system ]; then
    if run_with_progress "ClamAV imzo yangilash xizmati" sudo -n systemctl enable --now clamav-freshclam; then
        if ! systemctl is-active --quiet clamav-freshclam; then
            warning "ClamAV xizmati faol emas: systemctl status clamav-freshclam"
        fi
    else
        warning "ClamAV xizmatini qo'lda tekshiring: sudo systemctl enable --now clamav-freshclam"
    fi
else
    warning "systemd topilmadi; ClamAV imzo yangilanishini qo'lda sozlang."
fi

# ─── 2. FOYDALANUVCHI NOMINI SAQLASH ────────────────────────
step 2 "Foydalanuvchi va xizmatlar"
info "Foydalanuvchi: $DEFAULT_USER"
echo "$DEFAULT_USER" | sudo tee "$USER_FILE" > /dev/null
# [SEC-4] USER_FILE faqat root yoza/o'qiy olsin
sudo chmod 600 "$USER_FILE"
sudo chown root:root "$USER_FILE"

# ─── 3. ASOSIY YANGILASH SKRIPTINI YOZISH ───────────────────
spinner_start "Yangilash skripti yozilmoqda..."
sudo tee "$SCRIPT_PATH" > /dev/null <<'EOF'
#!/bin/bash
# === Har soatda root cron chaqiradigan asosiy skript ===

set -uo pipefail

LOG_FILE="/var/log/apt-cron.log"
LOG_MAX_DAYS=30
MIN_FREE_DISK_MB=500
USER_FILE="/etc/apt-update-user.txt"
STATE_DIR="/var/lib/apt-update-notify"

# ── Log yozish ───────────────────────────────────────────────
log() {
    printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" \
        | tee -a "$LOG_FILE" > /dev/null
}

# ── Foydalanuvchi nomini xavfsiz o'qish ─────────────────────
get_user() {
    local u
    u=$(cat "$USER_FILE" 2>/dev/null || true)
    # [SEC-5] Injection oldini olish — faqat xavfsiz nom qabul qilinadi
    if [[ ! "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        log "⛔ USER_FILE ichidagi nom xavfli: '$u'"
        exit 1
    fi
    echo "$u"
}

# ── Desktop notification ─────────────────────────────────────
notify() {
    local title="$1" body="$2" icon="${3:-dialog-information}" actions="${4:-}"
    local user_name user_id bus_path

    user_name=$(get_user)
    user_id=$(id -u "$user_name" 2>/dev/null || echo "")

    # [SEC-6] user_id faqat raqam bo'lishi kerak
    if [[ ! "$user_id" =~ ^[0-9]+$ ]]; then
        log "⚠ Noto'g'ri user ID — notification bekor qilindi."
        return
    fi

    bus_path="/run/user/$user_id/bus"
    # [SEC-7] DBus socket mavjudligini tekshirish
    if [ -S "$bus_path" ]; then
        if sudo -u "$user_name" env \
            DISPLAY=:0 \
            DBUS_SESSION_BUS_ADDRESS="unix:path=$bus_path" \
            gdbus call --session \
            --dest org.freedesktop.Notifications \
            --object-path /org/freedesktop/Notifications \
            --method org.freedesktop.Notifications.Notify \
            "APT Updater" 0 "$icon" "$title" "$body" \
            "[$actions]" "{}" 12000 > /dev/null 2>&1; then
            log "🔔 Notification yuborildi: $title"
        else
            log "⚠ Notification yuborilmadi: $title"
            return 1
        fi
    else
        log "⚠ DBus topilmadi ($user_name) — notification chiqarilmadi."
        return 1
    fi
}

# NetworkManager mavjud bo'lsa, uning bog'lanish holatidan foydalanamiz.
# Tarmoqni aniqlab bo'lmasa, APT haqiqiy xatoni o'zi tekshiradi.
network_available() {
    local state connectivity
    if command -v nmcli >/dev/null 2>&1; then
        state=$(LC_ALL=C nmcli -t -f STATE general 2>/dev/null || true)
        case "$state" in
            disconnected|disconnecting|asleep|connecting) return 1 ;;
            connected*)
                connectivity=$(LC_ALL=C nmcli networking connectivity 2>/dev/null || true)
                case "$connectivity" in none|limited|portal) return 1 ;; esac
                return 0 ;;
        esac
    fi
    if command -v ip >/dev/null 2>&1; then
        ip -4 route show default 2>/dev/null | grep -q . && return 0
        ip -6 route show default 2>/dev/null | grep -q . && return 0
        return 1
    fi
    return 0
}

notify_changed() {
    local key="$1" title="$2" body="$3" icon="$4" previous=""
    [ ! -r "$STATE_DIR/last-notification" ] || IFS= read -r previous < "$STATE_DIR/last-notification" || true
    [ "$previous" != "$key" ] || return 0
    if notify "$title" "$body" "$icon" "'open_log', '📋 Logni ochish'"; then
        printf '%s\n' "$key" > "$STATE_DIR/last-notification"
    fi
}

# ── Log tozalash ─────────────────────────────────────────────
log_cleanup() {
    [ ! -f "$LOG_FILE" ] && return
    local cutoff tmp
    cutoff=$(date -d "$LOG_MAX_DAYS days ago" '+%Y-%m-%d' 2>/dev/null || echo "")
    [ -z "$cutoff" ] && return
    # [SEC-8] mktemp — /tmp da oldindan taxminlab bo'lmaydigan nom
    tmp=$(mktemp /tmp/apt-log-clean.XXXXXX)
    awk -v cut="$cutoff" '
        /^[0-9]{4}-[0-9]{2}-[0-9]{2}/ { keep = ($1 >= cut) }
        keep { print }
    ' "$LOG_FILE" > "$tmp"
    cp "$tmp" "$LOG_FILE"
    rm -f "$tmp"
    log "🧹 Log tozalandi: $LOG_MAX_DAYS kundan eski yozuvlar o'chirildi."
}

# ── Disk bo'sh joyini tekshirish ─────────────────────────────
check_disk() {
    local path free_mb
    for path in /usr /var; do
        free_mb=$(df "$path" --output=avail -BM | tail -1 | tr -d 'M ')
        free_mb="${free_mb//[^0-9]/}"
        free_mb="${free_mb:-0}"
        log "💾 $path: bo'sh joy ${free_mb} MB"
        if [ "$free_mb" -lt "$MIN_FREE_DISK_MB" ]; then
            log "⛔ $path uchun disk joyi yetarli emas!"
            notify "⛔ Disk joyi yetarli emas" "$path: ${free_mb} MB" "dialog-error"
            exit 1
        fi
    done
}

# Natijalar global o'zgaruvchilarda: buyruq almashtirish exit kodini yashirmaydi.
APT_STATE=ok
APT_UPGRADED=unknown
APT_PENDING=unknown
APT_DETAIL=""
FLATPAK_STATE=skip
SNAP_STATE=skip
run_apt() {
    local output raw summary
    output=$(mktemp /tmp/apt-update-result.XXXXXX) || { APT_STATE=error; APT_DETAIL="vaqtinchalik fayl yaratilmadi"; return; }
    log "─── APT paket ro'yxati yangilanmoqda ───"
    if ! LC_ALL=C apt-get -o APT::Update::Error-Mode=any update -qq >"$output" 2>&1; then
        cat "$output" >> "$LOG_FILE"
        APT_STATE=error; APT_DETAIL="Paket ro'yxatini yangilashda xato (tarmoq yoki repozitoriy)"
        log "⛔ APT: $APT_DETAIL; eskirgan ro'yxat bilan yangilanmaydi."
        rm -f "$output"; return
    fi
    cat "$output" >> "$LOG_FILE"
    # Ba'zi APT versiyalari qisman xatoda nol qaytarishi mumkin.
    if grep -Eq '^(W:|E:|Err:)' "$output"; then
        APT_STATE=error; APT_DETAIL="APT ro'yxatida ogohlantirish; logni tekshiring"
        log "⚠ APT: $APT_DETAIL; yangilash o'tkazib yuborildi."
        rm -f "$output"; return
    fi
    log "─── APT yangilanmoqda (paket o'chirish taqiqlangan) ───"
    if ! LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get dist-upgrade -y --no-remove \
        -o Dpkg::Options::="--force-confold" >"$output" 2>&1; then
        cat "$output" >> "$LOG_FILE"
        APT_STATE=error; APT_DETAIL="Yangilash bajarilmadi yoki paket o'chirish talab qilindi"
        log "⛔ APT: $APT_DETAIL; logni tekshiring."
        rm -f "$output"; return
    fi
    cat "$output" >> "$LOG_FILE"
    summary=$(sed -nE 's/^([0-9]+) upgraded, .*$/\1/p; s/^Upgrading: *([0-9]+),.*$/\1/p' "$output" | tail -1)
    if [[ "$summary" =~ ^[0-9]+$ ]]; then APT_UPGRADED="$summary"; fi
    if raw=$(LC_ALL=C apt list --upgradable 2>>"$LOG_FILE"); then
        APT_PENDING=$(printf '%s\n' "$raw" | awk '/^Listing/{next} NF{c++} END{print c+0}')
    fi
    if [ "$APT_PENDING" = unknown ] || [ "$APT_UPGRADED" = unknown ]; then
        APT_STATE=warning; APT_DETAIL="Natija to'liq aniqlanmadi; logni tekshiring"
    elif [ "$APT_PENDING" -gt 0 ]; then
        APT_STATE=warning; APT_DETAIL="$APT_PENDING ta paket yangilanmay qoldi; hold va bog'liqliklarni tekshiring"
        log "⚠ APT: $APT_DETAIL"
        apt-mark showhold >> "$LOG_FILE" 2>&1 || true
    fi
    log "ℹ APT: yangilangan: $APT_UPGRADED; qolgan: $APT_PENDING."
    rm -f "$output"
}

run_flatpak() {
    command -v flatpak &>/dev/null || return
    log "─── Flatpak tizim yangilanishlari ───"
    if flatpak update --system -y >> "$LOG_FILE" 2>&1; then
        FLATPAK_STATE=ok
    else
        FLATPAK_STATE=error; log "⛔ Flatpak: yangilash xatosi."
    fi
}
run_snap() {
    command -v snap &>/dev/null || return
    log "─── Snap yangilanishlari ───"
    if snap refresh >> "$LOG_FILE" 2>&1; then
        SNAP_STATE=ok
    else
        SNAP_STATE=error; log "⛔ Snap: yangilash xatosi."
    fi
}

# ── locate bazasini yangilash ─────────────────────────────────
update_locate_db() {
    if ! command -v updatedb &>/dev/null; then
        log "ℹ updatedb topilmadi; locate bazasini yangilash o'tkazib yuborildi."
        return
    fi

    local state_dir="/var/lib/apt-update-notify"
    local stamp="$state_dir/updatedb-success" now last=0
    now=$(date +%s)
    if [ -f "$stamp" ]; then
        last=$(stat -c %Y "$stamp" 2>/dev/null || echo 0)
    fi
    if [ "$last" -le "$now" ] && [ $((now - last)) -lt 86400 ]; then
        return
    fi

    log "🔎 locate bazasi yangilanmoqda..."
    if updatedb >> "$LOG_FILE" 2>&1; then
        if mkdir -p "$state_dir" && touch "$stamp"; then
            log "✅ locate bazasi yangilandi."
        else
            log "⚠ locate bazasi yangilandi, ammo vaqt belgisi saqlanmadi."
        fi
    else
        log "⚠ updatedb bajarilmadi; keyingi ishga tushishda qayta uriniladi."
    fi
}

# ── Disk va yirik paketlar hisoboti (faqat o'qish) ────────────
disk_report() {
    log "💾 Disk bo'limlari (ishlatilgan/bo'sh):"
    df -h / /usr /var 2>&1 | awk 'NR == 1 || !seen[$NF]++' >> "$LOG_FILE"
    log "📦 O'rnatilgan eng yirik 20 ta APT paketi (taxminiy KiB):"
    dpkg-query -W -f='${db:Status-Status}\t${Installed-Size}\t${binary:Package}\n' 2>/dev/null |
        awk -F '\t' '$1 == "installed" && $2 ~ /^[0-9]+$/ {print $2 " KiB\t" $3}' |
        sort -rn | head -n 20 >> "$LOG_FILE"
    log "ℹ Hajmlar paket metama'lumotlariga asoslanadi; foydalanish chastotasini ko'rsatmaydi."
}

# ═══════════════════════════════════════════════════════════════
#  ASOSIY JARAYON
# ═══════════════════════════════════════════════════════════════

# [SEC-12] Skript faqat root sifatida ishlashi kerak
if [ "$(id -u)" -ne 0 ]; then
    echo "Bu skript root tomonidan chaqirilishi kerak." >&2
    exit 1
fi

# Bir vaqtning o'zida faqat bir yangilash sessiyasi ishlasin.
exec 8>/run/lock/apt-update-notify.lock
flock -n 8 || exit 0
mkdir -p "$STATE_DIR" || exit 1
# Oflayn paytda APT, Flatpak, Snap va bildirishnomalarni ishga tushirmang.
if ! network_available; then
    touch "$STATE_DIR/was-offline"
    exit 0
fi
reconnected=0
if [ -f "$STATE_DIR/was-offline" ]; then
    reconnected=1
    rm -f "$STATE_DIR/was-offline"
fi
LAST_CHECK="$STATE_DIR/last-update-check"
if [ "$reconnected" -eq 0 ] && [ -f "$LAST_CHECK" ]; then
    now=$(date +%s)
    last=$(stat -c %Y "$LAST_CHECK" 2>/dev/null || echo 0)
    if [ "$last" -le "$now" ] && [ $((now - last)) -lt 3600 ]; then
        exit 0
    fi
fi
log "══════════ Yangilash sessiyasi boshlandi ══════════"
log_cleanup
check_disk
run_apt
run_flatpak
run_snap
[ "$APT_STATE" = error ] || touch "$LAST_CHECK"
update_locate_db
disk_report

TIMESTAMP=$(date '+%H:%M:%S')
if [ "$APT_UPGRADED" = unknown ] && [ "$APT_PENDING" = unknown ]; then
    MSG="APT: yangilash natijasi aniqlanmadi"
else
    MSG="APT: yangilangan $APT_UPGRADED; qolgan $APT_PENDING"
fi
[ -z "$APT_DETAIL" ] || MSG+=$'\n'"$APT_DETAIL"
[ "$FLATPAK_STATE" != error ] || MSG+=$'\n'"Flatpak: yangilashda xato"
[ "$SNAP_STATE" != error ] || MSG+=$'\n'"Snap: yangilashda xato"
if [ "$APT_STATE" = error ] || [ "$FLATPAK_STATE" = error ] || [ "$SNAP_STATE" = error ]; then
    notify_changed "error|$APT_DETAIL|$FLATPAK_STATE|$SNAP_STATE" "⛔ Yangilashda xato — $TIMESTAMP" "$MSG" "dialog-error"
elif [ "$APT_STATE" = warning ]; then
    notify_changed "warning|$APT_DETAIL" "⚠ Yangilash: tekshirish kerak — $TIMESTAMP" "$MSG" "dialog-warning"
else
    notify_changed "ok|$APT_UPGRADED|$APT_PENDING" "ℹ Yangilash tekshirildi — $TIMESTAMP" "$MSG" "dialog-information"
fi

log "══════════ Sessiya yakunlandi ══════════"
EOF

# [SEC-13] Skript ruxsatlari: faqat root o'zgartira olsin
sudo chmod 755 "$SCRIPT_PATH"
sudo chown root:root "$SCRIPT_PATH"
spinner_stop
success "Yangilash skripti tayyor."

# ─── 4. LOG FAYLI RUXSATLARI ─────────────────────────────────
# [SEC-14] root yozadi (644) — foydalanuvchi faqat o'qiy oladi
sudo touch "$LOG_FILE"
sudo chmod 644 "$LOG_FILE"
sudo chown root:root "$LOG_FILE"

sudo install -o root -g root -m 755 "$SOURCE_DIR/security-audit.sh" "$SECURITY_SCRIPT_PATH"

# ─── 5. CRON JOB ─────────────────────────────────────────────
step 3 "Avtomatik jadval"
spinner_start "Cron job sozlanmoqda..."
EXISTING_CRON=$(sudo crontab -l 2>/dev/null || true)
NEW_CRON=$(echo "$EXISTING_CRON" | grep -v -e "apt-update-notify.sh" -e "apt-security-audit.sh" || true)
printf '%s\n%s\n%s\n' "$NEW_CRON" "*/5 * * * * $SCRIPT_PATH" "30 12 * * 1 $SECURITY_SCRIPT_PATH" | \
    grep -v '^[[:space:]]*$' | sudo crontab -
spinner_stop
success "Cron job qo'shildi: tarmoq har 5 daqiqada tekshiriladi."

# ─── 6. MONITOR SKRIPT ───────────────────────────────────────
step 4 "Bildirishnomalar"
spinner_start "Monitor skript yaratilmoqda..."
mkdir -p "$HOME/.local/bin" "$AUTOSTART_DIR"

# [SEC-15] Monitor root huquqisiz ishlaydi — faqat log o'qish va terminal
tee "$MONITOR_SCRIPT" > /dev/null <<'MONEOF'
#!/bin/bash
# === APT Notify Monitor — foydalanuvchi sessiyasida ishlaydi ===
# Root huquqi yo'q. Faqat log o'qiydi va terminal ochadi.

LOG_FILE="/var/log/apt-cron.log"

# [SEC-16] Faqat bitta nusxa ishlaydi — uid bilan unique lock
LOCK="/tmp/apt-notify-monitor-$(id -u).lock"
exec 9>"$LOCK"
flock -n 9 || exit 0

open_log() {
    # [SEC-17] exec bash qo'shilmadi — foydalanuvchi buyruq kirita olmasin
    local cmd="tail -n 80 -f '$LOG_FILE'"
    if command -v gnome-terminal &>/dev/null; then
        gnome-terminal --title="APT Log" -- bash -c "$cmd" &
    elif command -v xfce4-terminal &>/dev/null; then
        xfce4-terminal --title="APT Log" -e "bash -c \"$cmd\"" &
    elif command -v xterm &>/dev/null; then
        xterm -title "APT Log" -e "bash -c \"$cmd\"" &
    elif command -v konsole &>/dev/null; then
        konsole --title "APT Log" -e "bash -c \"$cmd\"" &
    fi
}

# [SEC-18] dbus-monitor faqat ActionInvoked signalini tinglaydi
#          to'liq session trafigini emas — minimal ruxsat
dbus-monitor --session \
    "type='signal',interface='org.freedesktop.Notifications',member='ActionInvoked'" \
    2>/dev/null | \
while IFS= read -r line; do
    # [SEC-19] grep -F (fixed string) — regex injection oldini olish
    if echo "$line" | grep -qF '"open_log"'; then
        open_log
    fi
done
MONEOF

# [SEC-20] Monitor faqat egasi bajara olsin
chmod 700 "$MONITOR_SCRIPT"
spinner_stop
success "Monitor skript tayyor."

# ─── 7. AUTOSTART ────────────────────────────────────────────
spinner_start "Autostart sozlanmoqda..."
tee "$AUTOSTART_FILE" > /dev/null <<EOF
[Desktop Entry]
Type=Application
Name=APT Notify Monitor
Exec=$MONITOR_SCRIPT
Comment=APT notification tugmasini kuzatadi
Terminal=false
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
EOF
chmod 644 "$AUTOSTART_FILE"
spinner_stop
success "Autostart sozlandi."

# ─── 8. XULOSA ───────────────────────────────────────────────
step 5 "Tayyor"
echo ""
echo -e "${GREEN}══════════════════════════════════════════════${NC}"
success "O'rnatish muvaffaqiyatli yakunlandi!"
echo -e "${GREEN}══════════════════════════════════════════════${NC}"
echo ""
echo "  📌 Cron:     Tarmoq har 5 daqiqada; yangilash ko‘pi bilan har soatda"
echo "  🔐 Audit:    Dushanba 12:30 → $SECURITY_SCRIPT_PATH"
echo "  📋 Log:      tail -f $LOG_FILE"
echo "  🔔 Monitor:  $MONITOR_SCRIPT"
echo "  💾 Min disk: ${MIN_FREE_DISK_MB} MB"
echo "  🧹 Log:      loyiha logi ${LOG_MAX_DAYS} kun saqlanadi; journal sozlamasi o‘zgarmaydi"
echo "  🔎 locate:   updatedb mavjud bo'lsa, kuniga bir marta yangilanadi"
echo ""
echo "  🧪 Sinab ko'rish: sudo $SCRIPT_PATH"
echo ""

# Eski monitor nusxasini o'ldirib, yangisini ishga tushirish
pkill -f "apt-notify-monitor" 2>/dev/null || true
sleep 0.3
spinner_start "Monitor ishga tushirilmoqda..."
nohup "$MONITOR_SCRIPT" > /dev/null 2>&1 &
_mpid=$!
sleep 0.6
spinner_stop
success "Monitor ishga tushdi (PID: $_mpid)"
