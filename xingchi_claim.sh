#!/data/data/com.termux/files/usr/bin/bash
# xingchi_claim.sh — Menu Termux tự động claim credit Xingchi API (daily check-in)
# API: GET/POST https://api.xingchiapi.com/api/v1/user/checkin
# Flow (theo README L0NE-6/Xingchi-Daily): GET trạng thái -> POST (không body)
# -> GET lại, chỉ tính CLAIMED khi claimed_today=true sau POST.
# Token dùng ở đây là panel JWT trong localStorage key "auth_token" sau khi đăng nhập
# tại https://xingchiapi.com — KHÔNG phải API key (sk-...) dùng cho /v1/models.
# Token chỉ lưu trên máy, file 600, không bao giờ in ra log hay màn hình.

APP_VERSION="1.2.4"
API_BASE="${XINGCHI_API_BASE:-https://api.xingchiapi.com}"
REMOTE_BASE="${XINGCHI_REMOTE_BASE:-https://raw.githubusercontent.com/khahdihdz/xingchi-claim-termux/main}"
CHECKIN_URL="$API_BASE/api/v1/user/checkin"
ME_URL="$API_BASE/api/v1/auth/me"
CONFIG_DIR="$HOME/.config/xingchi"
ACCOUNTS_FILE="${XINGCHI_ACCOUNTS_FILE:-$CONFIG_DIR/accounts.txt}"
CACHE_DIR="$HOME/.cache/xingchi"
LOG_FILE="$CACHE_DIR/claim.log"
HISTORY_FILE="$CACHE_DIR/history.jsonl"
BALANCE_CACHE="$CACHE_DIR/balance_cache.txt"
BALANCE_CACHE_MAX_AGE=300
# Màu cho khung số dư (chỉ khi in ra terminal thật; ghi log/pipe thì không màu).
# Dùng $'...' để \033 thành ký tự ESC thật — viết '\033' trong dấu nháy
# thường chỉ ra 4 ký tự chữ, Termux sẽ in luôn mã ra màn hình (lỗi v1.2.2/1.2.3).
if [ -t 1 ]; then
    C_BOLD=$'\033[1m'; C_GREEN=$'\033[1;32m'; C_YELLOW=$'\033[1;33m'
    C_CYAN=$'\033[36m'; C_RESET=$'\033[0m'
else
    C_BOLD=''; C_GREEN=''; C_YELLOW=''; C_CYAN=''; C_RESET=''
fi
JOB_ID=1001
DAILY_WRAPPER="$HOME/.local/bin/xingchi-daily"

mkdir -p "$CONFIG_DIR" "$CACHE_DIR" 2>/dev/null
touch "$ACCOUNTS_FILE" 2>/dev/null
chmod 600 "$ACCOUNTS_FILE" 2>/dev/null

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"; }

# json_get <json> <key> — lấy giá trị đơn giản, ưu tiên python3, fallback grep.
json_get() {
    local json="$1" key="$2"
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c "import sys,json
try:
    d=json.load(sys.stdin); v=d.get('$key','')
    if v=='' and isinstance(d.get('data'),dict):
        v=d['data'].get('$key','')
    print('true' if v is True else 'false' if v is False else v)
except Exception:
    print('')" 2>/dev/null
    else
        printf '%s' "$json" | grep -o "\"$key\"[[:space:]]*:[[:space:]]*[^,}]*" | head -n1 \
            | sed 's/.*:[[:space:]]*//; s/^"//; s/"$//'
    fi
}

# api_get <token> — in body ra stdout, HTTP code ra stderr (dòng cuối).
api_get() {
    local token="$1" tmp
    tmp="$(mktemp "$CACHE_DIR/resp.XXXXXX")" || return 1
    local code
    code="$(curl -s -m 30 --retry 2 -o "$tmp" -w '%{http_code}' \
        -H "Authorization: Bearer $token" -H 'Accept: application/json' \
        "$CHECKIN_URL" 2>/dev/null)"
    cat "$tmp"; echo "HTTP_CODE:$code" >&2
    rm -f "$tmp"
}

# api_post <token> — POST không body, KHÔNG retry (tránh gửi trùng).
api_post() {
    local token="$1" tmp
    tmp="$(mktemp "$CACHE_DIR/resp.XXXXXX")" || return 1
    local code
    code="$(curl -s -m 30 -o "$tmp" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer $token" -H 'Accept: application/json' \
        "$CHECKIN_URL" 2>/dev/null)"
    cat "$tmp"; echo "HTTP_CODE:$code" >&2
    rm -f "$tmp"
}

# claim_one <label> <token> [query-only] — xử lý 1 tài khoản, in kết quả 1 dòng.
claim_one() {
    local label="$1" token="$2" query_only="${3:-0}"
    local body code status amount total_count total_amount next_claim_at enabled claimed
    body="$(api_get "$token" 2>"$CACHE_DIR/code.tmp")"
    code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
    rm -f "$CACHE_DIR/code.tmp"

    if [ -z "$code" ] || [ "$code" = "000" ]; then
        printf '[✗] %s: không kết nối được api.xingchiapi.com (mạng/timeout).\n' "$label"
        log "[$label] NETWORK_ERROR"
        return 1
    fi
    if [ "$code" = "401" ] || [ "$code" = "403" ]; then
        printf '[✗] %s: token hết hạn hoặc sai (HTTP %s). Đăng nhập lại web rồi thêm token mới.\n' "$label" "$code"
        log "[$label] AUTH_EXPIRED http=$code"
        return 1
    fi
    if [ "$code" != "200" ]; then
        printf '[✗] %s: API trả HTTP %s: %s\n' "$label" "$code" "$(json_get "$body" "message")"
        log "[$label] API_ERROR http=$code"
        return 1
    fi

    enabled="$(json_get "$body" "enabled")"
    claimed="$(json_get "$body" "claimed_today")"
    amount="$(json_get "$body" "amount")"
    total_count="$(json_get "$body" "total_count")"
    total_amount="$(json_get "$body" "total_amount")"
    next_claim_at="$(json_get "$body" "next_claim_at")"
    balance="$(json_get "$body" "balance")"
    bal_suffix=""; [ -n "$balance" ] && bal_suffix=" | số dư: $(format_number "$balance")"

    if [ "$enabled" = "false" ]; then
        printf '[i] %s: check-in đang tắt phía server (enabled=false). Trạm có thể đã dừng hoạt động.\n' "$label"
        log "[$label] INACTIVE"
        return 0
    fi
    if [ "$claimed" = "true" ]; then
        printf '[✓] %s: hôm nay đã nhận rồi (ALREADY). Tổng: %s lần / %s%s.\n' "$label" "${total_count:-?}" "$(fmt_or_q "$total_amount")" "$bal_suffix"
        log "[$label] ALREADY total_count=$total_count total_amount=$total_amount"
        return 0
    fi
    if [ "$query_only" = "1" ]; then
        printf '[i] %s: hôm nay chưa nhận. Phần thưởng dự kiến: %s (lần nhận tới: %s)%s.\n' "$label" "$(fmt_or_q "$amount")" "${next_claim_at:-?}" "$bal_suffix"
        return 0
    fi

    # Chưa nhận -> POST claim, rồi GET lại để xác nhận.
    local post_body post_code
    post_body="$(api_post "$token" 2>"$CACHE_DIR/code.tmp")"
    post_code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
    rm -f "$CACHE_DIR/code.tmp"
    if [ "$post_code" != "200" ] && [ "$post_code" != "409" ]; then
        printf '[✗] %s: POST claim lỗi HTTP %s: %s\n' "$label" "$post_code" "$(json_get "$post_body" "message")"
        log "[$label] POST_ERROR http=$post_code"
        return 1
    fi
    # POST xong thì GET lại để xác nhận. Server đôi khi cần vài giây mới cập
    # nhật trạng thái, và 409 thường nghĩa là "hôm nay đã nhận rồi" nên thử
    # lại tối đa 2 lần trước khi kết luận là chưa xác nhận được.
    local attempt
    for attempt in 1 2; do
        sleep 3
        body="$(api_get "$token" 2>"$CACHE_DIR/code.tmp")"
        code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
        rm -f "$CACHE_DIR/code.tmp"
        claimed="$(json_get "$body" "claimed_today")"
        amount="$(json_get "$body" "amount")"
        total_count="$(json_get "$body" "total_count")"
        total_amount="$(json_get "$body" "total_amount")"
        balance="$(json_get "$body" "balance")"
        bal_suffix=""; [ -n "$balance" ] && bal_suffix=" | số dư: $balance"
        if [ "$code" = "200" ] && [ "$claimed" = "true" ]; then
            printf '[✓] %s: đã nhận xong! +%s (tổng: %s lần / %s%s).\n' "$label" "$(fmt_or_q "$amount")" "${total_count:-?}" "$(fmt_or_q "$total_amount")" "$bal_suffix"
            log "[$label] CLAIMED amount=$amount total_count=$total_count total_amount=$total_amount"
            printf '{"date":"%s","label":"%s","status":"CLAIMED","amount":"%s","total_count":"%s","total_amount":"%s"}\n' \
                "$(date '+%Y-%m-%d')" "$label" "$amount" "$total_count" "$total_amount" >> "$HISTORY_FILE"
            return 0
        fi
    done
    # Vẫn chưa xác nhận được: lưu nguyên văn JSON server trả về (không chứa
    # token) để gửi cho Muse xem server thật sự nói gì.
    printf '%s' "$body" > "$CACHE_DIR/last_response.json"
    printf '[?] %s: đã gửi POST (HTTP %s) nhưng GET lại 2 lần vẫn chưa thấy claimed_today=true.\n' "$label" "$post_code"
    printf '    Server trả về: enabled=%s claimed_today=%s amount=%s message=%s\n' \
        "$(json_get "$body" "enabled")" "$claimed" "${amount:-?}" "$(json_get "$body" "message")"
    printf '    Đã lưu nguyên văn JSON vào %s — chạy "xingchi --debug-status" rồi gửi kết quả cho Muse để xem.\n' "$CACHE_DIR/last_response.json"
    log "[$label] UNCONFIRMED post_http=$post_code get_http=$code claimed=$claimed"
    return 1
}

list_accounts() { grep -v '^[[:space:]]*$' "$ACCOUNTS_FILE" 2>/dev/null | grep -v '^#'; }

claim_all() {
    local query_only="${1:-0}" n=0 rc=0 line label token
    if [ -z "$(list_accounts)" ]; then
        echo "[!] Chưa có tài khoản nào. Chọn mục 3 để thêm token trước."
        return 1
    fi
    while IFS='|' read -r label token _rest; do
        [ -z "$token" ] && continue
        n=$((n + 1))
        claim_one "$label" "$token" "$query_only" || rc=1
    done <<EOF
$(list_accounts)
EOF
    echo "--- Xong $n tài khoản. Log: $LOG_FILE"
    # Claim xong thì làm mới số dư để đầu menu hiện số mới ngay lần sau.
    refresh_balance_cache >/dev/null 2>&1
    return "$rc"
}

# api_me <token> — GET /api/v1/auth/me (thông tin tài khoản + số dư).
# In body ra stdout, HTTP code ra stderr (dòng cuối), như api_get.
api_me() {
    local token="$1" tmp
    tmp="$(mktemp "$CACHE_DIR/resp.XXXXXX")" || return 1
    local code
    code="$(curl -s -m 30 --retry 2 -o "$tmp" -w '%{http_code}' \
        -H "Authorization: Bearer $token" -H 'Accept: application/json' \
        "$ME_URL" 2>/dev/null)"
    cat "$tmp"; echo "HTTP_CODE:$code" >&2
    rm -f "$tmp"
}

# api_me_fast <token> — như api_me nhưng timeout ngắn (8s, không retry),
# dùng để làm mới số dư ở đầu menu mà không bắt người dùng chờ lâu.
api_me_fast() {
    local token="$1" tmp
    tmp="$(mktemp "$CACHE_DIR/resp.XXXXXX")" || return 1
    local code
    code="$(curl -s -m 8 -o "$tmp" -w '%{http_code}' \
        -H "Authorization: Bearer $token" -H 'Accept: application/json' \
        "$ME_URL" 2>/dev/null)"
    cat "$tmp"; echo "HTTP_CODE:$code" >&2
    rm -f "$tmp"
}

# refresh_balance_cache — lấy số dư mới cho mọi tài khoản, lưu vào cache
# (mỗi dòng: tên|số dư|thời gian). Tài khoản nào lấy lỗi thì giữ lại số dư
# cũ trong cache (nếu có) để đầu menu vẫn hiện số thay vì trống.
refresh_balance_cache() {
    local line label token body code balance old tmp_cache now
    [ -z "$(list_accounts)" ] && return 0
    tmp_cache="$(mktemp "$CACHE_DIR/bal.XXXXXX")" || return 1
    now="$(date +%s)"
    while IFS='|' read -r label token _rest; do
        [ -z "$token" ] && continue
        body="$(api_me_fast "$token" 2>"$CACHE_DIR/code.tmp")"
        code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
        rm -f "$CACHE_DIR/code.tmp"
        balance=""
        [ "$code" = "200" ] && balance="$(json_get "$body" "balance")"
        if [ -n "$balance" ]; then
            printf '%s|%s|%s\n' "$label" "$balance" "$now" >> "$tmp_cache"
        else
            old="$(grep "^${label}|" "$BALANCE_CACHE" 2>/dev/null | tail -n1)"
            [ -n "$old" ] && printf '%s\n' "$old" >> "$tmp_cache"
        fi
    done <<EOF
$(list_accounts)
EOF
    mv "$tmp_cache" "$BALANCE_CACHE"
}

# format_number <số> — định dạng kiểu Việt Nam cho dễ đọc:
# 1250.50 -> 1.250,50 ; 999 -> 999 ; 1250500.75 -> 1.250.500,75
format_number() {
    local num="$1" sign="" int dec out=""
    case "$num" in
        -*) sign="-"; num="${num#-}" ;;
    esac
    case "$num" in
        *.*) int="${num%%.*}"; dec="${num#*.}" ;;
        *)   int="$num"; dec="" ;;
    esac
    while [ ${#int} -gt 3 ]; do
        out=".${int: -3}$out"
        int="${int:0:${#int}-3}"
    done
    out="$int$out"
    if [ -n "$dec" ]; then printf '%s%s,%s' "$sign" "$out" "$dec";
    else printf '%s%s' "$sign" "$out"; fi
}

# fmt_or_q <số> — format_number, nhưng trống thì in "?" thay vì 0.
fmt_or_q() {
    if [ -n "$1" ]; then format_number "$1"; else printf '?'; fi
}

# ensure_balance_cache — cache còn mới (dưới 5 phút) thì dùng luôn, không
# gọi mạng; cache cũ hoặc chưa có thì làm mới trước.
ensure_balance_cache() {
    local mtime now age
    if [ -f "$BALANCE_CACHE" ]; then
        mtime="$(stat -c %Y "$BALANCE_CACHE" 2>/dev/null || echo 0)"
        now="$(date +%s)"
        age=$((now - mtime))
        [ "$age" -ge "$BALANCE_CACHE_MAX_AGE" ] && refresh_balance_cache
    else
        refresh_balance_cache
    fi
}

# balance_header_line — dòng số dư dạng ngắn "tên: số | tên: số" (giữ lại
# cho chỗ cần một dòng). Không có tài khoản hoặc lấy lỗi thì trả chuỗi trống.
balance_header_line() {
    local line label balance out=""
    ensure_balance_cache
    while IFS='|' read -r label balance _rest; do
        [ -z "$balance" ] && continue
        [ -n "$out" ] && out="$out | "
        out="$out$label: $(format_number "$balance")"
    done < "$BALANCE_CACHE" 2>/dev/null
    printf '%s' "$out"
}

# print_big_balance — in số dư to, rõ ràng trong khung viền, số tô đậm màu
# xanh lá, định dạng kiểu Việt Nam. Dùng ở đầu menu và cuối mục 8.
# Trả 1 khi không có số dư nào để hiện.
print_big_balance() {
    local label balance _rest line width border pad i
    local -a rows=()
    ensure_balance_cache
    [ -f "$BALANCE_CACHE" ] || return 1
    while IFS='|' read -r label balance _rest; do
        [ -z "$balance" ] && continue
        rows+=("$label: $(format_number "$balance")")
    done < "$BALANCE_CACHE" 2>/dev/null
    [ ${#rows[@]} -eq 0 ] && return 1
    # Chiều rộng khung = dòng dài nhất (tối thiểu bằng chữ "SỐ DƯ").
    width=5
    for line in "${rows[@]}"; do
        [ ${#line} -gt $width ] && width=${#line}
    done
    border="$(printf '%*s' $((width + 2)) '' | tr ' ' '═')"
    printf '%s╔%s╗%s\n' "$C_CYAN" "$border" "$C_RESET"
    pad=$((width - 5))
    printf '%s║ %s%sSỐ DƯ%s%*s %s║%s\n' "$C_CYAN" "$C_RESET" "$C_BOLD$C_YELLOW" "$C_RESET" "$pad" '' "$C_CYAN" "$C_RESET"
    for line in "${rows[@]}"; do
        label="${line%%: *}"
        balance="${line#*: }"
        pad=$((width - ${#line}))
        printf '%s║ %s%s: %s%s%s%*s %s║%s\n' "$C_CYAN" "$C_RESET" "$label" "$C_BOLD$C_GREEN" "$balance" "$C_RESET" "$pad" '' "$C_CYAN" "$C_RESET"
    done
    printf '%s╚%s╝%s\n' "$C_CYAN" "$border" "$C_RESET"
    return 0
}

# show_balance — xem số dư credit hiện có của từng tài khoản.
show_balance() {
    local line label token body code username balance quota used tmp_cache now
    if [ -z "$(list_accounts)" ]; then
        echo "[!] Chưa có tài khoản nào. Chọn mục 3 để thêm token trước."
        return 1
    fi
    tmp_cache="$(mktemp "$CACHE_DIR/bal.XXXXXX")" || tmp_cache=""
    now="$(date +%s)"
    while IFS='|' read -r label token _rest; do
        [ -z "$token" ] && continue
        body="$(api_me "$token" 2>"$CACHE_DIR/code.tmp")"
        code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
        rm -f "$CACHE_DIR/code.tmp"
        if [ -z "$code" ] || [ "$code" = "000" ]; then
            printf '[✗] %s: không kết nối được api.xingchiapi.com (mạng/timeout).\n' "$label"
            continue
        fi
        if [ "$code" = "401" ] || [ "$code" = "403" ]; then
            printf '[✗] %s: token hết hạn hoặc sai (HTTP %s). Đăng nhập lại web rồi thêm token mới.\n' "$label" "$code"
            continue
        fi
        if [ "$code" != "200" ]; then
            printf '[✗] %s: API trả HTTP %s: %s\n' "$label" "$code" "$(json_get "$body" "message")"
            continue
        fi
        username="$(json_get "$body" "username")"
        [ -z "$username" ] && username="$(json_get "$body" "name")"
        [ -z "$username" ] && username="$(json_get "$body" "email")"
        balance="$(json_get "$body" "balance")"
        quota="$(json_get "$body" "quota")"
        used="$(json_get "$body" "used_quota")"
        if [ -n "$balance" ]; then
            printf '[✓] %s%s: số dư hiện có: %s' "$label" "$([ -n "$username" ] && printf ' (%s)' "$username")" "$(format_number "$balance")"
            [ -n "$quota" ] && printf ' | hạn mức: %s' "$(format_number "$quota")"
            [ -n "$used" ] && printf ' | đã dùng: %s' "$(format_number "$used")"
            printf '\n'
            log "[$label] BALANCE balance=$balance quota=$quota used=$used"
            [ -n "$tmp_cache" ] && printf '%s|%s|%s\n' "$label" "$balance" "$now" >> "$tmp_cache"
        else
            printf '[?] %s: server không trả trường balance. JSON nhận được:\n%s\n' "$label" "$body"
            printf '    Gửi đoạn JSON trên cho Muse để xem tên trường số dư thật.\n'
            log "[$label] BALANCE_UNKNOWN"
        fi
    done <<EOF
$(list_accounts)
EOF
    # Lưu số dư vừa lấy được vào cache để đầu menu hiện ngay lần sau.
    if [ -n "$tmp_cache" ]; then
        [ -s "$tmp_cache" ] && mv "$tmp_cache" "$BALANCE_CACHE"
        rm -f "$tmp_cache"
    fi
    # Hiện lại số dư to, rõ ràng ở cuối mục xem số dư.
    print_big_balance
}

# debug_status — in nguyên văn JSON trạng thái của từng tài khoản (không chứa
# token, chỉ có trạng thái check-in) để gửi cho Muse xem server thật sự trả gì.
debug_status() {
    local line label token body code
    if [ -z "$(list_accounts)" ]; then
        echo "[!] Chưa có tài khoản nào. Chọn mục 3 để thêm token trước."
        return 1
    fi
    while IFS='|' read -r label token _rest; do
        [ -z "$token" ] && continue
        body="$(api_get "$token" 2>"$CACHE_DIR/code.tmp")"
        code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
        rm -f "$CACHE_DIR/code.tmp"
        printf '=== %s checkin (HTTP %s) ===\n%s\n' "$label" "$code" "$body"
        printf 'parsed: enabled=%s claimed_today=%s amount=%s total_count=%s total_amount=%s next_claim_at=%s balance=%s\n' \
            "$(json_get "$body" "enabled")" "$(json_get "$body" "claimed_today")" \
            "$(json_get "$body" "amount")" "$(json_get "$body" "total_count")" \
            "$(json_get "$body" "total_amount")" "$(json_get "$body" "next_claim_at")" \
            "$(json_get "$body" "balance")"
        body="$(api_me "$token" 2>"$CACHE_DIR/code.tmp")"
        code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
        rm -f "$CACHE_DIR/code.tmp"
        printf '=== %s auth/me (HTTP %s) ===\n%s\n' "$label" "$code" "$body"
        printf 'parsed: username=%s balance=%s quota=%s used_quota=%s\n' \
            "$(json_get "$body" "username")" "$(json_get "$body" "balance")" \
            "$(json_get "$body" "quota")" "$(json_get "$body" "used_quota")"
    done <<EOF
$(list_accounts)
EOF
}

add_account() {
    local label token tmp
    printf 'Tên gợi nhớ cho tài khoản (vd: chinh): '
    read -r label
    [ -z "$label" ] && { echo "[!] Tên trống, hủy."; return 1; }
    printf 'Dán panel token (nhập ẩn, không hiện trên màn hình): '
    read -rs token
    echo
    [ -z "$token" ] && { echo "[!] Token trống, hủy."; return 1; }
    case "$token" in
        eyJ*) ;;
        *)
            printf '[!] Token thường bắt đầu bằng eyJ (JWT). Token vừa dán không giống. Vẫn lưu? [y/N]: '
            read -r yn
            [ "$yn" != "y" ] && [ "$yn" != "Y" ] && { echo "Đã hủy."; return 1; }
            ;;
    esac
    # Ghi file bằng awk + file tạm, KHÔNG dùng sed: token có thể chứa ký tự
    # đặc biệt (&, |, /, \) làm lệnh sed viết sai và không lưu được mà vẫn
    # báo thành công (lỗi gặp ở v1.2.2 trở về trước).
    if awk -F'|' -v lbl="$label" '$1 == lbl {found=1} END {exit !found}' "$ACCOUNTS_FILE" 2>/dev/null; then
        tmp="$(mktemp "$CONFIG_DIR/acct.XXXXXX")" || { echo "[!] Không tạo được file tạm."; return 1; }
        awk -F'|' -v lbl="$label" '$1 != lbl' "$ACCOUNTS_FILE" > "$tmp"
        printf '%s|%s\n' "$label" "$token" >> "$tmp"
        mv "$tmp" "$ACCOUNTS_FILE"
        chmod 600 "$ACCOUNTS_FILE"
        if awk -F'|' -v lbl="$label" '$1 == lbl {found=1} END {exit !found}' "$ACCOUNTS_FILE" 2>/dev/null; then
            echo "[✓] Đã cập nhật token cho '$label'."
        else
            echo "[!] Lỗi: không lưu được token mới, thử lại."
            return 1
        fi
    else
        printf '%s|%s\n' "$label" "$token" >> "$ACCOUNTS_FILE"
        chmod 600 "$ACCOUNTS_FILE"
        echo "[✓] Đã thêm tài khoản '$label'."
    fi
    log "[system] account added/updated: $label"
}

delete_account() {
    local i=0 line label
    if [ -z "$(list_accounts)" ]; then echo "[!] Chưa có tài khoản nào."; return 1; fi
    echo "Tài khoản hiện có:"
    while IFS='|' read -r label token _rest; do
        [ -z "$token" ] && continue
        i=$((i + 1))
        printf '%s. %s (token dài %s ký tự)\n' "$i" "$label" "${#token}"
    done <<EOF
$(list_accounts)
EOF
    printf 'Chọn số để xóa (Enter để hủy): '
    read -r n
    [ -z "$n" ] && return 0
    label="$(list_accounts | sed -n "${n}p" | cut -d'|' -f1)"
    [ -z "$label" ] && { echo "[!] Số không đúng."; return 1; }
    sed -i "/^${label}|/d" "$ACCOUNTS_FILE"
    echo "[✓] Đã xóa '$label'."
    log "[system] account deleted: $label"
}

toggle_daily_job() {
    if ! command -v termux-job-scheduler >/dev/null 2>&1; then
        echo "[!] Cần app Termux:API (cài từ F-Droid) mới dùng được lịch tự động."
        echo "    Cài xong thì chạy lại mục này. Hoặc chạy tay mỗi ngày: xingchi --claim-all"
        return 1
    fi
    if [ -f "$CONFIG_DIR/daily_job_on" ]; then
        termux-job-scheduler --cancel --job-id "$JOB_ID" 2>/dev/null
        rm -f "$CONFIG_DIR/daily_job_on"
        echo "[✓] Đã tắt job tự động mỗi ngày."
        log "[system] daily job disabled"
    else
        cat > "$DAILY_WRAPPER" <<'WRAPPER'
#!/data/data/com.termux/files/usr/bin/bash
# Wrapper cho termux-job-scheduler: claim Xingchi mỗi ngày, không mở menu.
exec "$HOME/.local/bin/xingchi" --claim-all >> "$HOME/.cache/xingchi/daily.log" 2>&1
WRAPPER
        chmod +x "$DAILY_WRAPPER"
        mkdir -p "$CACHE_DIR"
        termux-job-scheduler --job-id "$JOB_ID" --period-ms 86400000 --persisted true \
            --network any --script "$DAILY_WRAPPER" 2>/dev/null
        touch "$CONFIG_DIR/daily_job_on"
        echo "[✓] Đã bật job tự động: claim 1 lần/ngày (Android có thể dời giờ chạy khi tiết kiệm pin)."
        echo "    Xem log job ở: $CACHE_DIR/daily.log"
        log "[system] daily job enabled"
    fi
}

show_menu() {
    clear
    echo "===== Xingchi Daily Claim v$APP_VERSION ====="
    echo "API: api.xingchiapi.com  |  Tài khoản: $(list_accounts | wc -l)  |  Job ngày: $([ -f "$CONFIG_DIR/daily_job_on" ] && echo BẬT || echo TẮT)"
    if ! print_big_balance; then
        echo "Số dư: (chưa lấy được — chọn mục 8 để xem)"
    fi
    echo "1. Claim ngay (tất cả tài khoản)"
    echo "2. Chỉ xem trạng thái (không claim)"
    echo "3. Thêm / cập nhật tài khoản (token)"
    echo "4. Xóa tài khoản"
    echo "5. Xem lịch sử claim gần đây"
    echo "6. Bật / tắt tự động claim mỗi ngày"
    echo "7. Cập nhật lên bản mới (tự xóa bản cũ)"
    echo "8. Xem số dư credit hiện có"
    echo "e. Thoát"
    printf 'Chọn [1-8, e]: '
}

# update_self — tự cập nhật: tải bản mới về file tạm, kiểm tra (bash -n +
# APP_VERSION khớp VERSION trên remote) rồi MỚI xóa bản cũ và thay bằng bản
# mới. Bản cũ không bao giờ bị xóa trước khi bản mới được kiểm tra xong,
# và file tạm hỏng cũng không bao giờ đè lên bản đang chạy.
update_self() {
    local self_path remote_ver tmp_ver tmp_new got_ver cb
    self_path="$(readlink -f "$0" 2>/dev/null || echo "$0")"
    cb="$(date +%s)"
    # Dọn file tạm cũ của các lần cập nhật trước (KHÔNG dọn sau khi đã tải
    # bản mới, vì file tạm mới cũng nằm trong các mẫu này).
    rm -f "$CACHE_DIR"/ver.* "$CACHE_DIR"/new.* "$CACHE_DIR"/resp.* 2>/dev/null
    tmp_ver="$(mktemp "$CACHE_DIR/ver.XXXXXX")" || { echo "[!] Không tạo được file tạm."; return 1; }
    tmp_new="$(mktemp "$CACHE_DIR/new.XXXXXX")" || { rm -f "$tmp_ver"; echo "[!] Không tạo được file tạm."; return 1; }

    echo "[i] Đang kiểm tra bản mới (hiện tại v$APP_VERSION)..."
    if ! curl -fsSL -H 'Cache-Control: no-cache' "$REMOTE_BASE/VERSION?cb=$cb" -o "$tmp_ver" 2>/dev/null; then
        echo "[!] Không tải được VERSION từ GitHub. Kiểm tra mạng rồi thử lại."
        rm -f "$tmp_ver" "$tmp_new"; return 1
    fi
    remote_ver="$(tr -d ' \r\n' < "$tmp_ver")"
    rm -f "$tmp_ver"
    if [ -z "$remote_ver" ]; then
        echo "[!] VERSION trên GitHub trống hoặc lỗi. Hủy cập nhật, bản cũ còn nguyên."
        rm -f "$tmp_new"; return 1
    fi
    if [ "$remote_ver" = "$APP_VERSION" ]; then
        echo "[✓] Đang là bản mới nhất (v$APP_VERSION), không cần cập nhật."
        rm -f "$tmp_new"; return 0
    fi
    if [ "$(printf '%s\n%s\n' "$APP_VERSION" "$remote_ver" | sort -V | tail -n1)" != "$remote_ver" ]; then
        echo "[!] Bản trên GitHub (v$remote_ver) cũ hơn bản hiện tại (v$APP_VERSION). Không hạ cấp."
        rm -f "$tmp_new"; return 1
    fi
    echo "[i] Có bản mới v$remote_ver, đang tải..."
    if ! curl -fsSL -H 'Cache-Control: no-cache' "$REMOTE_BASE/xingchi_claim.sh?cb=$cb" -o "$tmp_new" 2>/dev/null; then
        echo "[!] Không tải được bản mới. Hủy cập nhật, bản cũ còn nguyên."
        rm -f "$tmp_new"; return 1
    fi
    if ! bash -n "$tmp_new" 2>/dev/null; then
        echo "[!] Bản mới tải về lỗi cú pháp, đã bỏ. Bản cũ còn nguyên."
        rm -f "$tmp_new"; return 1
    fi
    got_ver="$(grep -m1 '^APP_VERSION=' "$tmp_new" | cut -d'"' -f2)"
    if [ "$got_ver" != "$remote_ver" ]; then
        echo "[!] Bản mới tải về ghi v${got_ver:-?} nhưng VERSION báo v$remote_ver (có thể cache cũ). Hủy cập nhật, bản cũ còn nguyên."
        rm -f "$tmp_new"; return 1
    fi
    # Bản mới đã qua kiểm tra: giờ mới xóa bản cũ, rồi thay bằng bản mới.
    rm -f "$self_path"
    mv "$tmp_new" "$self_path"
    chmod +x "$self_path"
    hash -r 2>/dev/null || true
    echo "[✓] Đã cập nhật v$APP_VERSION -> v$remote_ver, bản cũ đã xóa."
    log "[system] updated $APP_VERSION -> $remote_ver"
    exec bash "$self_path" --version
}

# --- Chế độ không mở menu (cho job tự động) ---
case "${1:-}" in
    --claim-all) claim_all 0; exit $? ;;
    --status)    claim_all 1; exit $? ;;
    --update)    update_self; exit $? ;;
    --debug-status) debug_status; exit $? ;;
    --balance)   show_balance; exit $? ;;
    --version)   echo "xingchi v$APP_VERSION"; exit 0 ;;
    --help)      echo "Dùng: xingchi [--claim-all | --status | --update | --debug-status | --balance | --version]"; echo "Không tham số: mở menu."; exit 0 ;;
esac

while true; do
    show_menu
    read -r choice
    case "$choice" in
        1) claim_all 0 ;;
        2) claim_all 1 ;;
        3) add_account ;;
        4) delete_account ;;
        5) echo "--- 20 lần claim gần nhất ---"; tail -n 20 "$HISTORY_FILE" 2>/dev/null || echo "(chưa có lịch sử)"; echo "--- log gần nhất ---"; tail -n 10 "$LOG_FILE" 2>/dev/null ;;
        6) toggle_daily_job ;;
        7) update_self ;;
        8) show_balance ;;
        e|E) echo "Tạm biệt!"; exit 0 ;;
        *) echo "[!] Chọn 1-8 hoặc e." ;;
    esac
    echo
    printf 'Nhấn Enter để quay lại menu... '
    read -r _
done
