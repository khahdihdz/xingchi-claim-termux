#!/data/data/com.termux/files/usr/bin/bash
# xingchi_claim.sh — Menu Termux tự động claim credit Xingchi API (daily check-in)
# API: GET/POST https://api.xingchiapi.com/api/v1/user/checkin
# Flow (theo README L0NE-6/Xingchi-Daily): GET trạng thái -> POST (không body)
# -> GET lại, chỉ tính CLAIMED khi claimed_today=true sau POST.
# Token dùng ở đây là panel JWT trong localStorage key "token" sau khi đăng nhập
# tại https://xingchiapi.com — KHÔNG phải API key (sk-...) dùng cho /v1/models.
# Token chỉ lưu trên máy, file 600, không bao giờ in ra log hay màn hình.

APP_VERSION="1.0.0"
API_BASE="${XINGCHI_API_BASE:-https://api.xingchiapi.com}"
CHECKIN_URL="$API_BASE/api/v1/user/checkin"
CONFIG_DIR="$HOME/.config/xingchi"
ACCOUNTS_FILE="${XINGCHI_ACCOUNTS_FILE:-$CONFIG_DIR/accounts.txt}"
CACHE_DIR="$HOME/.cache/xingchi"
LOG_FILE="$CACHE_DIR/claim.log"
HISTORY_FILE="$CACHE_DIR/history.jsonl"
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

    if [ "$enabled" = "false" ]; then
        printf '[i] %s: check-in đang tắt phía server (enabled=false). Trạm có thể đã dừng hoạt động.\n' "$label"
        log "[$label] INACTIVE"
        return 0
    fi
    if [ "$claimed" = "true" ]; then
        printf '[✓] %s: hôm nay đã nhận rồi (ALREADY). Tổng: %s lần / %s.\n' "$label" "${total_count:-?}" "${total_amount:-?}"
        log "[$label] ALREADY total_count=$total_count total_amount=$total_amount"
        return 0
    fi
    if [ "$query_only" = "1" ]; then
        printf '[i] %s: hôm nay chưa nhận. Phần thưởng dự kiến: %s (lần nhận tới: %s).\n' "$label" "${amount:-?}" "${next_claim_at:-?}"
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
    sleep 1
    body="$(api_get "$token" 2>"$CACHE_DIR/code.tmp")"
    code="$(grep -o 'HTTP_CODE:[0-9]*' "$CACHE_DIR/code.tmp" | cut -d: -f2)"
    rm -f "$CACHE_DIR/code.tmp"
    claimed="$(json_get "$body" "claimed_today")"
    amount="$(json_get "$body" "amount")"
    total_count="$(json_get "$body" "total_count")"
    total_amount="$(json_get "$body" "total_amount")"
    if [ "$code" = "200" ] && [ "$claimed" = "true" ]; then
        printf '[✓] %s: đã nhận xong! +%s (tổng: %s lần / %s).\n' "$label" "${amount:-?}" "${total_count:-?}" "${total_amount:-?}"
        log "[$label] CLAIMED amount=$amount total_count=$total_count total_amount=$total_amount"
        printf '{"date":"%s","label":"%s","status":"CLAIMED","amount":"%s","total_count":"%s","total_amount":"%s"}\n' \
            "$(date '+%Y-%m-%d')" "$label" "$amount" "$total_count" "$total_amount" >> "$HISTORY_FILE"
        return 0
    fi
    printf '[?] %s: đã gửi POST (HTTP %s) nhưng GET lại chưa thấy claimed_today=true. Chạy lại mục 2 để kiểm tra.\n' "$label" "$post_code"
    log "[$label] UNCONFIRMED post_http=$post_code"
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
    return "$rc"
}

add_account() {
    local label token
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
    if grep -q "^${label}|" "$ACCOUNTS_FILE" 2>/dev/null; then
        sed -i "s|^${label}|.*|${label}|${token}|" "$ACCOUNTS_FILE"
        echo "[✓] Đã cập nhật token cho '$label'."
    else
        printf '%s|%s\n' "$label" "$token" >> "$ACCOUNTS_FILE"
        echo "[✓] Đã thêm tài khoản '$label'."
    fi
    chmod 600 "$ACCOUNTS_FILE"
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
    echo "1. Claim ngay (tất cả tài khoản)"
    echo "2. Chỉ xem trạng thái (không claim)"
    echo "3. Thêm / cập nhật tài khoản (token)"
    echo "4. Xóa tài khoản"
    echo "5. Xem lịch sử claim gần đây"
    echo "6. Bật / tắt tự động claim mỗi ngày"
    echo "e. Thoát"
    printf 'Chọn [1-6, e]: '
}

# --- Chế độ không mở menu (cho job tự động) ---
case "${1:-}" in
    --claim-all) claim_all 0; exit $? ;;
    --status)    claim_all 1; exit $? ;;
    --version)   echo "xingchi v$APP_VERSION"; exit 0 ;;
    --help)      echo "Dùng: xingchi [--claim-all | --status | --version]"; echo "Không tham số: mở menu."; exit 0 ;;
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
        e|E) echo "Tạm biệt!"; exit 0 ;;
        *) echo "[!] Chọn 1-6 hoặc e." ;;
    esac
    echo
    printf 'Nhấn Enter để quay lại menu... '
    read -r _
done
