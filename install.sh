#!/data/data/com.termux/files/usr/bin/bash
# install.sh — Cài lệnh `xingchi` (Xingchi Daily Claim) trên Termux
# Chạy: curl -fsSL <link-raw>/install.sh | bash   (hoặc: bash install.sh)
# Cài vào $HOME/.local/bin/xingchi, token lưu ở $HOME/.config/xingchi (không đụng tới file đó khi cập nhật).
set -e
APP_VERSION="1.0.0"
BIN_DIR="$HOME/.local/bin"
BIN="$BIN_DIR/xingchi"
SRC_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"

echo "[i] Cài Xingchi Daily Claim v$APP_VERSION..."
mkdir -p "$BIN_DIR"
# Xóa bản cũ trước để không bị file cũ đè lên (stale copy).
rm -f "$BIN" "$BIN_DIR/xingchi-daily"
if [ -f "$SRC_DIR/xingchi_claim.sh" ]; then
    cp "$SRC_DIR/xingchi_claim.sh" "$BIN"
else
    # Cài từ xa: tải thẳng file mới nhất, chống cache cũ.
    curl -fsSL "https://raw.githubusercontent.com/khahdihdz/xingchi-claim-termux/main/xingchi_claim.sh?cb=$(date +%s)" -o "$BIN"
fi
chmod +x "$BIN"
mkdir -p "$HOME/.config/xingchi" "$HOME/.cache/xingchi"
touch "$HOME/.config/xingchi/accounts.txt"
chmod 600 "$HOME/.config/xingchi/accounts.txt"
hash -r 2>/dev/null || true
echo "[✓] Xong! Gõ: xingchi"
echo "    Lần đầu: mở menu, chọn mục 3 để thêm panel token rồi chọn mục 1 để claim."
"$BIN" --version
