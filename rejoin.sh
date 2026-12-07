#!/usr/bin/env bash
# ============================================================================
#  REJOIN.sh - tự vào lại Roblox khi bị out / treo / rò RAM (Termux, Android)
#  Bản rút gọn viết lại từ cách agent gốc làm, chỉ giữ phần cốt lõi.
# ----------------------------------------------------------------------------
#  CÁCH DÙNG
#    bash REJOIN.sh             # chạy liên tục (Ctrl+C để dừng)
#    bash REJOIN.sh --once      # kiểm tra 1 lượt rồi thoát (để test)
#    bash REJOIN.sh --dry       # chạy nhưng KHÔNG relaunch, chỉ in quyết định
#
#  Sửa mấy biến ở khối CONFIG bên dưới là đủ: package, placeId, link private.
#
# ============================================================================
#  NÓ HOẠT ĐỘNG THẾ NÀO (đọc 1 lần là hiểu)
# ----------------------------------------------------------------------------
#  4 nguồn phát hiện "cần vào lại":
#    1. Process chết       - pidof không còn PID. Đây là nguồn chính, chạy được
#                            cả khi không root. Đếm đủ OFFLINE_STRIKES lần liên
#                            tiếp mới vào lại (tránh lúc game đang load).
#    2. Logcat báo lỗi     - đọc log của đúng PID, bắt 19 mã out game
#                            (266 267 268 271 272 273 274 275 276 277 278
#                             279 517 524 529 610 769 772 773) + mấy câu
#                            "lost connection / kicked / idle 20 minutes".
#                            Chỉ đọc được khi có root (hoặc READ_LOGS).
#    3. Định kỳ            - cứ PERIODIC_MIN phút vào lại 1 lần cho sạch
#                            (0 = tắt).
#    4. Rò RAM             - sau 45 phút uptime, RAM+swap (commit) vượt ngưỡng
#                            VÀ tăng thêm >=380MB so với mốc ban đầu VÀ tốc độ
#                            tăng >=60MB/h, xác nhận 3 lần trong 180s mới vào
#                            lại. Đây là phần giữ tab không phình tới lúc bị
#                            Android kill.
#
#  4 lớp chặn trước khi vào lại (rất quan trọng, thiếu là hỏng acc):
#    a. Cooldown theo mã lỗi: 267 -> 0/20/45/90/120s, 266 -> 0/15/35/60s
#       (lần 1 vào ngay, lần 2 chờ 20s... tránh vào lại liên tục bị flag)
#    b. Giãn cách giữa các tab: STAGGER giây, mở lần lượt chứ không ồ ạt
#    c. Đang trong lúc khởi động (chưa đủ LAUNCH_GRACE giây): không đếm lỗi
#    d. Cooldown chung: 15 phút giữa 2 lần vào lại do rò RAM
#
#  Trình tự relaunch (đúng như agent gốc, bỏ phần cookie):
#    1. am force-stop package (đóng hẳn, không để xác process)
#    2. chờ 0.8s
#    3. am start -p <pkg> -a android.intent.action.VIEW -d roblox://placeId=..&linkCode=..
#    4. chờ LAUNCH_GRACE giây rồi mới bắt đầu tính lỗi lại
#    5. chờ STAGGER giây mới mở tab kế tiếp
#
#  PHẦN TÔI CỐ TÌNH KHÔNG LÀM (bạn tự build nếu cần):
#    - Inject cookie .ROBLOSECURITY vào từng bản clone: agent gốc ghi đè
#      app_webview/Default/Cookies bằng sqlite. Không có cookie thì Roblox vẫn
#      giữ phiên đăng nhập sẵn trên máy, nên bản này chạy được mà không cần.
#      Chỉ cần khi bạn chạy NHIỀU package clone cho NHIỀU acc khác nhau.
#    - Chia cửa sổ (window bounds) cho từng tab: agent gốc đặt vị trí/kích
#      thước từng cửa sổ để xếp lưới. Không có thì các tab chồng nhau, vẫn chạy.
#    - Presence API: agent hỏi presence.roblox.com để biết acc còn trong game
#      không (cần cookie). Bản này dùng process sống/chết, đủ cho 1 máy.
#    - Khoá OOM score / renice: agent gốc ghi /proc/<pid>/oom_score_adj = -300.
#      Nếu bạn có root và muốn thêm, chèn 1 dòng sau khi launch:
#        su -c "echo -300 > /proc/$PID/oom_score_adj"
# ============================================================================

set -u

# ------------------------------- CONFIG -------------------------------------
PKGS="${PKGS:-}"                  # để trống = tự tìm mọi package có "roblox"
PLACE_ID="${PLACE_ID:-8737899170}"            # 8737899170 = PS99
PRIVATE_LINK="${PRIVATE_LINK:-}"             # link private server (hoặc linkCode)
LAUNCH_GRACE="${LAUNCH_GRACE:-70}"           # giây ân hạn sau khi mở
OFFLINE_STRIKES="${OFFLINE_STRIKES:-3}"      # chết 3 lần liên tiếp mới rejoin
REJOIN_DELAY="${REJOIN_DELAY:-8}"            # chờ trước khi mở lại
STAGGER="${STAGGER:-20}"                     # giãn cách giữa các tab
PERIODIC_MIN="${PERIODIC_MIN:-0}"            # 0 = tắt vào lại định kỳ
TICK="${TICK:-15}"                           # chu kỳ quét (giây)
LEAK_ENABLED="${LEAK_ENABLED:-1}"
LEAK_MIN_UPTIME="${LEAK_MIN_UPTIME:-2700}"
LEAK_GROWTH_MB="${LEAK_GROWTH_MB:-380}"
LEAK_SLOPE_MB_H="${LEAK_SLOPE_MB_H:-60}"
LEAK_CONFIRM="${LEAK_CONFIRM:-3}"
LEAK_ABS_MB="${LEAK_ABS_MB:-0}"              # 0 = tự tính theo RAM máy
# ---------------------------------------------------------------------------

STATE="${HOME:-/data/data/com.termux/files/home}/.rejoin_state"
LOG="$STATE/rejoin.log"
DRY=0
ONCE=0
for a in "$@"; do
  case "$a" in
    --dry)  DRY=1 ;;
    --once) ONCE=1 ;;
  esac
done
mkdir -p "$STATE"
touch "$LOG"

C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_B=$'\033[36m'; C_0=$'\033[0m'
log()  { printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }
ok()   { log "${C_G}$*${C_0}"; }
warn() { log "${C_Y}$*${C_0}"; }
bad()  { log "${C_R}$*${C_0}"; }

# ---------------------------------------------------------------- tiện ích ---
have_root() { command -v su >/dev/null 2>&1 && su -c id 2>/dev/null | grep -q 'uid=0'; }
as_root()   { su -c "$1" 2>/dev/null; }

find_pkgs() {
  if [ -n "$PKGS" ]; then printf '%s\n' $PKGS; return; fi
  pm list packages 2>/dev/null | sed 's/^package://' | grep -i 'roblox' | sort -u
}
pkg_pid()  { pidof "$1" 2>/dev/null | awk '{print $1}'; }
st_file()  { printf '%s/%s' "$STATE" "$1"; }

# RAM (RSS + swap) tính bằng MB. Không đọc được /proc thì thử qua root.
read_commit_mb() {
  local pid="$1" s
  s="$(cat "/proc/$pid/status" 2>/dev/null)"
  if [ -z "$s" ] && have_root; then s="$(as_root "cat /proc/$pid/status")"; fi
  [ -n "$s" ] || { echo 0; return; }
  printf '%s\n' "$s" | awk '/^VmRSS|^VmSwap/{sum+=$2} END{printf "%d", sum/1024}'
}
read_uptime_sec() {
  local pid="$1" start now
  # bỏ "pid (comm) " trước rồi lấy field 20 = starttime
  start="$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print int($20)}')"
  [ -n "${start:-}" ] || { echo 0; return; }
  now="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
  echo $(( now - start / 100 ))
}

# Ngưỡng commit tuyệt đối (bám theo cách agent gốc tính)
auto_abs_mb() {
  local total swap
  total="$(awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)"
  swap="$(awk '/^SwapTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)"
  if [ "${total:-0}" -ge 10240 ]; then echo 2350;
  elif [ "${total:-0}" -ge 6500 ]; then echo 1950;
  elif [ "${total:-0}" -gt 0 ]; then echo 1750; else echo 2200; fi
}
THRESH="${LEAK_ABS_MB}"
[ "$THRESH" -le 0 ] && THRESH="$(auto_abs_mb)"

# ------------------------------------------------------- phát hiện out game ---
CODES='266|267|268|271|272|273|274|275|276|277|278|279|517|524|529|610|769|772|773'

# trả về mã lỗi nếu log của đúng PID có dấu hiệu out game
logcat_code() {
  local pid="$1" line low seg dump
  dump="$(logcat -d -b main -t 400 2>/dev/null)" || return 0
  [ -n "$dump" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      *" $pid "*) : ;;
      *) continue ;;
    esac
    low="$(printf '%s' "$line" | tr 'A-Z' 'a-z')"
    seg="$(printf '%s' "$low" | sed -nE "s/.*(error code|connection ?error|disconnect[a-z ]*|kicked)[^0-9]{0,20}($CODES).*/\2/p")"
    if [ -n "$seg" ]; then printf '%s' "$seg"; return 0; fi
    case "$low" in
      *"idled for 20 minutes"*)   printf '278'; return 0 ;;
      *"same account launched"*)  printf '273'; return 0 ;;
      *"lost connection to the game server"*|*"please check your internet connection"*|*"unable to contact server"*) printf '277'; return 0 ;;
      *"you have been kicked"*|*"kicked from this experience"*) printf '267'; return 0 ;;
    esac
  done <<< "$dump"
}

# cooldown theo mã lỗi (giống agent gốc)
cooldown_for() {
  local code="$1" streak="$2"
  case "$code" in
    267) case "$streak" in 1) echo 0;; 2) echo 20;; 3) echo 45;; 4) echo 90;; *) echo 120;; esac ;;
    266) case "$streak" in 1) echo 0;; 2) echo 15;; 3) echo 35;; *) echo 60;; esac ;;
    *)   echo 0 ;;
  esac
}

# --------------------------------------------------------------- relaunch ---
build_uri() {
  if [ -n "$PRIVATE_LINK" ]; then
    case "$PRIVATE_LINK" in
      roblox://*|robloxmobile://*) printf '%s' "$PRIVATE_LINK" ;;
      *privateServerLinkCode=*|*linkCode=*)
        local c; c="$(printf '%s' "$PRIVATE_LINK" | sed -n 's/.*[?&]\(privateServerLinkCode\|linkCode\)=\([^&]*\).*/\2/p')"
        printf 'roblox://placeId=%s&linkCode=%s' "$PLACE_ID" "${c:-$PRIVATE_LINK}" ;;
      *) printf 'roblox://placeId=%s&linkCode=%s' "$PLACE_ID" "$PRIVATE_LINK" ;;
    esac
  else
    printf 'roblox://placeId=%s' "$PLACE_ID"
  fi
}

rejoin_one() {
  local pkg="$1" pid="$2" reason="$3" uri
  uri="$(build_uri)"
  if [ "$DRY" -eq 1 ]; then
    warn "[DRY] sẽ vào lại $pkg (lý do: $reason) -> $uri"
    return 0
  fi
  warn "→ Vào lại $pkg (lý do: $reason)"
  if have_root; then
    as_root "am force-stop $pkg" >/dev/null 2>&1
  else
    am force-stop "$pkg" >/dev/null 2>&1
  fi
  sleep 0.8
  # nếu vẫn còn xác process thì kill đúng PID (không dùng pkill)
  pid="$(pkg_pid "$pkg")"
  [ -n "$pid" ] && have_root && as_root "kill -9 $pid" >/dev/null 2>&1
  sleep "$REJOIN_DELAY"
  if have_root; then
    as_root "am start -p $pkg -a android.intent.action.VIEW -d '$uri'" >/dev/null 2>&1
  else
    am start -p "$pkg" -a android.intent.action.VIEW -d "$uri" >/dev/null 2>&1
  fi
  date +%s > "$(st_file "$pkg.launch")"
  echo 0 > "$(st_file "$pkg.miss")"
  ok "  đã mở lại $pkg"
  sleep "$STAGGER"
}

# ------------------------------------------------------------ vòng kiểm tra ---
scan_once() {
  local pkg pid now launch_ts miss last_rj code streak cd uptime commit base slope mem_ts
  local f_confirm f_over over_for
  now="$(date +%s)"
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    pid="$(pkg_pid "$pkg")"
    launch_ts="$(cat "$(st_file "$pkg.launch")" 2>/dev/null || echo 0)"
    miss="$(cat "$(st_file "$pkg.miss")" 2>/dev/null || echo 0)"
    last_rj="$(cat "$(st_file "$pkg.rejoin")" 2>/dev/null || echo 0)"
    streak="$(cat "$(st_file "$pkg.streak")" 2>/dev/null || echo 0)"

    # --- 1. process chết
    if [ -z "$pid" ]; then
      if [ $(( now - launch_ts )) -lt "$LAUNCH_GRACE" ]; then
        continue                      # đang trong thời gian ân hạn
      fi
      miss=$(( miss + 1 )); echo "$miss" > "$(st_file "$pkg.miss")"
      if [ "$miss" -ge "$OFFLINE_STRIKES" ]; then
        rejoin_one "$pkg" "" "process chết (${miss} lần)"
        echo "$now" > "$(st_file "$pkg.rejoin")"
        : > "$(st_file "$pkg.mem")"
      else
        warn "$pkg: không thấy process (${miss}/${OFFLINE_STRIKES})"
      fi
      continue
    fi
    echo 0 > "$(st_file "$pkg.miss")"

    # --- 2. logcat báo lỗi
    code="$(logcat_code "$pid")"
    if [ -n "${code:-}" ]; then
      streak=$(( streak + 1 )); echo "$streak" > "$(st_file "$pkg.streak")"
      cd="$(cooldown_for "$code" "$streak")"
      if [ $(( now - last_rj )) -ge "$cd" ]; then
        rejoin_one "$pkg" "$pid" "lỗi $code"
        echo "$now" > "$(st_file "$pkg.rejoin")"
        : > "$(st_file "$pkg.mem")"
        continue
      fi
      warn "$pkg: lỗi $code nhưng còn cooldown $(( cd - (now - last_rj) ))s"
    fi

    # --- 3. định kỳ
    if [ "$PERIODIC_MIN" -gt 0 ] && [ "$launch_ts" -gt 0 ]; then
      if [ $(( now - launch_ts )) -ge $(( PERIODIC_MIN * 60 )) ]; then
        rejoin_one "$pkg" "$pid" "định kỳ ${PERIODIC_MIN}p"
        echo "$now" > "$(st_file "$pkg.rejoin")"
        : > "$(st_file "$pkg.mem")"
        continue
      fi
    fi

    # --- 4. rò RAM
    [ "$LEAK_ENABLED" -eq 1 ] || continue
    uptime="$(read_uptime_sec "$pid")"
    [ "${uptime:-0}" -ge "$LEAK_MIN_UPTIME" ] || continue
    commit="$(read_commit_mb "$pid")"
    [ "$commit" -gt 0 ] || continue
    if [ ! -s "$(st_file "$pkg.mem")" ]; then
      printf '%s %s\n' "$now" "$commit" > "$(st_file "$pkg.mem")"; continue
    fi
    base="$(awk '{print $2}' "$(st_file "$pkg.mem")")"
    mem_ts="$(awk '{print $1}' "$(st_file "$pkg.mem")")"
    slope="$(awk -v n="$now" -v c="$commit" -v t="$mem_ts" -v b="$base" \
             'BEGIN{ h=(n-t)/3600.0; if(h<0.02) h=0.02; printf "%d", (c-b)/h }')"
    if [ "$commit" -ge "$THRESH" ] && [ $(( commit - base )) -ge "$LEAK_GROWTH_MB" ] && [ "$slope" -ge "$LEAK_SLOPE_MB_H" ]; then
      f_confirm="$(st_file "$pkg.leakn")"; f_over="$(st_file "$pkg.leakts")"
      streak="$(cat "$f_confirm" 2>/dev/null || echo 0)"
      streak=$(( streak + 1 )); echo "$streak" > "$f_confirm"
      [ -s "$f_over" ] || date +%s > "$f_over"
      over_for=$(( now - $(cat "$f_over" 2>/dev/null || echo "$now") ))
      if [ "$streak" -ge "$LEAK_CONFIRM" ] && [ "$over_for" -ge 180 ]; then
        if [ $(( now - last_rj )) -ge 900 ]; then
          rejoin_one "$pkg" "$pid" "rò RAM (${commit}MB, +$(( commit - base ))MB, ${slope}MB/h)"
          echo "$now" > "$(st_file "$pkg.rejoin")"
          : > "$(st_file "$pkg.mem")"; echo 0 > "$f_confirm"; : > "$f_over"
          continue
        fi
      fi
      warn "$pkg: RAM ${commit}MB (+$(( commit - base ))MB, ${slope}MB/h) - xác nhận ${streak}/${LEAK_CONFIRM}"
    else
      echo 0 > "$(st_file "$pkg.leakn")"; : > "$(st_file "$pkg.leakts")"
      # cập nhật lại mốc nếu RAM đã giảm
      [ "$commit" -lt "$base" ] && printf '%s %s\n' "$now" "$commit" > "$(st_file "$pkg.mem")"
    fi
  done < <(find_pkgs)
}

# -------------------------------------------------------------------- main ---
mapfile -t _p < <(find_pkgs)
if [ "${#_p[@]}" -eq 0 ]; then
  bad "Không thấy package Roblox nào. Sửa biến PKGS ở đầu file."
  exit 1
fi
ok "Theo dõi ${#_p[@]} package: ${_p[*]}"
ok "Ngưỡng RAM: ${THRESH}MB | ân hạn ${LAUNCH_GRACE}s | strikes ${OFFLINE_STRIKES} | dry=$DRY"
have_root || warn "Không có root: sẽ không đọc được logcat và /proc của app khác (vẫn dùng được pidof)."
log "---- bắt đầu ----"

while true; do
  scan_once
  [ "$ONCE" -eq 1 ] && break
  sleep "$TICK"
done
