# Xingchi Daily Claim — Menu Termux tự động claim credit xingchiapi.com

Menu Termux claim credit check-in hằng ngày của Xingchi API (星驰API公益站).
Chạy 1 lệnh `xingchi` là claim cho tất cả tài khoản đã lưu, có kiểm tra trạng thái
trước/sau để chắc chắn credit đã cộng.

## Cách claim hoạt động (đã xác minh)

- Endpoint: `GET /api/v1/user/checkin` rồi `POST /api/v1/user/checkin` (không body),
  rồi `GET` lại lần nữa. Chỉ tính là CLAIMED khi sau POST, `claimed_today=true`.
- Xác thực: header `Authorization: Bearer <panel JWT>`.
- Đã kiểm chứng ngày 01/12/2026: `GET` không token trả đúng
  `{"code":"UNAUTHORIZED","message":"Authorization header is required"}` (HTTP 401),
  chứng tỏ endpoint có thật. Các trường trả về: `enabled`, `claimed_today`,
  `amount`, `total_count`, `total_amount`, `next_claim_at`.
- Trạng thái xử lý: đã nhận rồi → ALREADY; `enabled=false` → INACTIVE;
  token hết hạn (401/403) → báo đổi token; POST xong mà GET lại chưa thấy
  `claimed_today=true` → UNCONFIRMED, chạy lại để kiểm tra.

## ⚠️ Lưu ý quan trọng trước khi dùng

- Trang tổng hợp BaiPiao đánh giá trạm này có thể đã chết: 27 phiếu "còn dùng được"
  so với 59 phiếu "không còn hiệu lực" (31%). Script không đảm bảo claim được —
  nó gọi đúng API và báo đúng kết quả server trả về, nên Blake sẽ biết ngay
  trạm còn sống hay không từ lần chạy đầu tiên.
- Số tiền thưởng mỗi ngày không có con số chính thức công bố; ví dụ trong tài liệu
  bên thứ ba là `amount: "1"`.

## Lấy token ở đâu (quan trọng nhất)

Token cần dùng là **panel JWT** — token trình duyệt web lưu trong localStorage
key `auth_token` sau khi Blake đăng nhập tại https://xingchiapi.com.
**Không phải** API key (`sk-...`) dùng cho `/v1/models` trong bot Telegram,
cái đó không claim được.

**Cách lấy — trên máy tính (khuyên dùng):**

1. Mở https://xingchiapi.com/login trên trình duyệt máy tính, đăng nhập
   (email + mật khẩu, hoặc "Continue with Linux.do").
2. Bấm F12 → tab **Application** (Chrome/Edge) → **Local Storage** →
   chọn `https://xingchiapi.com` → tìm key `auth_token`, copy giá trị
   (bắt đầu bằng `eyJ...`).
3. Trên điện thoại, mở Termux, chạy `xingchi`, chọn mục **3**, dán token vào
   (nhập ẩn, không hiện trên màn hình). Token chỉ lưu trên máy tại
   `~/.config/xingchi/accounts.txt` (quyền 600), script không bao giờ in token
   ra màn hình hay log.
4. Không dán token vào chat, không gửi token cho ai.

**Cách lấy — trên điện thoại (Chrome, không cần máy tính):**

1. Đăng nhập sẵn tại https://xingchiapi.com trên Chrome điện thoại.
2. Tạo 1 bookmark mới, đặt địa chỉ (URL) của bookmark là:
   `javascript:prompt('auth_token',localStorage.getItem('auth_token'))`
3. Mở lại trang xingchiapi.com (đã đăng nhập), bấm vào bookmark vừa tạo —
   hộp thoại hiện ra chứa token, copy nó.
4. Dán vào Termux như cách trên (mục 3 của menu `xingchi`).

Lưu ý: token có hạn sử dụng (trang lưu cả `token_expires_at`, có cơ chế
refresh). Nếu script báo `token hết hạn hoặc sai (HTTP 401)` thì đăng nhập
lại web và lấy token mới theo 1 trong 2 cách trên, rồi cập nhật ở mục 3.

## Cài đặt trên Termux

```bash
# Cách 1: tải 2 file về rồi cài (file đính kèm trong chat)
bash install.sh
# Cách 2: cài trực tiếp từ file xingchi_claim.sh đã tải về
cp xingchi_claim.sh ~/.local/bin/xingchi && chmod +x ~/.local/bin/xingchi
hash -r
xingchi
```

Yêu cầu: `curl` (thường có sẵn trên Termux). JSON parse dùng `python3` nếu có,
không có thì tự fallback sang grep — vẫn chạy được.

## Menu

```
1. Claim ngay (tất cả tài khoản)
2. Chỉ xem trạng thái (không claim)
3. Thêm / cập nhật tài khoản (token)
4. Xóa tài khoản
5. Xem lịch sử claim gần đây
6. Bật / tắt tự động claim mỗi ngày
7. Cập nhật lên bản mới (tự xóa bản cũ)
8. Xem số dư credit hiện có
e. Thoát
```

Dùng không mở menu (cho job tự động hoặc test nhanh):

```bash
xingchi --claim-all   # claim tất cả, không mở menu
xingchi --status      # chỉ xem trạng thái
xingchi --update      # cập nhật lên bản mới nhất
xingchi --balance     # xem số dư credit hiện có
xingchi --debug-status  # in nguyên văn JSON trạng thái (không chứa token) để gửi cho Muse xem
xingchi --version
```

## Xem số dư credit hiện có (mục 8)

- **Số dư hiện ngay ở đầu menu**, to và rõ ràng trong một khung viền riêng,
  dưới dòng tiêu đề, mỗi lần mở menu:
  ```
  ╔═══════════════════════╗
  ║ SỐ DƯ                 ║
  ║ khanhsak3r: 1.250,50   ║
  ╚═══════════════════════╝
  ```
  Chữ "SỐ DƯ" tô đậm màu vàng, con số tô đậm màu xanh lá, số định dạng kiểu
  Việt Nam (dấu chấm ngăn nghìn, dấu phẩy thập phân: `1.250,50` thay vì
  `1250.50`). Có nhiều tài khoản thì mỗi tài khoản một dòng trong khung.
  Mục **8** cũng in lại khung này ở cuối. Số dư được lưu cache 5 phút —
  trong 5 phút thì menu hiện ngay không cần gọi mạng; quá 5 phút thì tự làm
  mới (timeout 8 giây mỗi tài khoản, mạng chậm cũng không bắt chờ lâu); lấy
  lỗi thì vẫn hiện số dư cũ trong cache thay vì trống. Claim xong (mục 1)
  số dư cũng tự làm mới để lần mở menu sau hiện số mới.
- Chạy mục **8** hoặc `xingchi --balance` để xem chi tiết: script gọi
  `GET /api/v1/auth/me` bằng cùng panel token (endpoint này trang web dùng
  để lấy thông tin tài khoản — đã kiểm chứng tồn tại: gọi không token trả
  HTTP 401 `Authorization header is required`), rồi in số dư (`balance`)
  kèm hạn mức (`quota`) và đã dùng (`used_quota`) nếu server trả.
- Ngoài ra, mục **1** (claim) và mục **2** (xem trạng thái) cũng hiện số dư
  kèm theo nếu server trả trường `balance` trong kết quả check-in.
- Nếu server không trả trường `balance` (tên trường thực tế chưa xác minh
  được vì chưa có token thật để xem JSON `/auth/me`), script in nguyên văn
  JSON nhận được để Blake gửi cho Muse xem tên trường thật. `xingchi
  --debug-status` cũng in cả JSON `/auth/me` để chẩn đoán.

## Cập nhật (tự xóa bản cũ)

- Chạy `xingchi --update` hoặc mục **7** trong menu.
- Quy trình: tải `VERSION` trên GitHub (chống cache) → nếu đã là bản mới nhất
  thì dừng; nếu có bản mới hơn thì tải `xingchi_claim.sh` về file tạm →
  kiểm tra `bash -n` và đối chiếu `APP_VERSION` trong file với `VERSION` →
  chỉ khi bản mới qua hết kiểm tra mới **xóa bản cũ** (`rm`) rồi thay bằng
  bản mới (`mv`), sau đó chạy lại để hiện phiên bản mới.
- Nếu mạng lỗi, file tải về lỗi cú pháp, hoặc phiên bản không khớp (cache cũ),
  cập nhật hủy và **bản cũ còn nguyên** — không bao giờ xóa bản cũ trước khi
  bản mới được kiểm tra xong. `install.sh` cũng kiểm tra `APP_VERSION` sau
  khi cài và báo lỗi nếu bản cài không đúng phiên bản mong muốn.

## Tự động mỗi ngày (mục 6)

- Cần app **Termux:API** (cài từ F-Droid). Bật mục 6 sẽ đăng ký job
  `termux-job-scheduler` chạy 1 lần/ngày (86.400.000 ms), chạy
  `~/.local/bin/xingchi-daily` → `xingchi --claim-all`, log ở
  `~/.cache/xingchi/daily.log`.
- Android có thể dời giờ chạy khi tiết kiệm pin (Doze), nên giờ claim không
  chính xác từng phút — claim hằng ngày vẫn đủ vì check-in tính theo ngày.
- Không có Termux:API thì chạy tay mỗi ngày: `xingchi --claim-all`.

## File & log trên máy

- Lệnh: `~/.local/bin/xingchi`
- Tài khoản: `~/.config/xingchi/accounts.txt` — mỗi dòng `tên|token`, quyền 600
- Lịch sử claim: `~/.cache/xingchi/history.jsonl` (không chứa token)
- Log: `~/.cache/xingchi/claim.log`, log job ngày: `~/.cache/xingchi/daily.log`

## Xử lý lỗi thường gặp

| Báo gì | Nghĩa là gì |
|---|---|
| `token hết hạn hoặc sai (HTTP 401)` | Panel JWT hết hạn — đăng nhập lại web, lấy token mới, mục 3 cập nhật |
| `check-in đang tắt (enabled=false)` | Server tắt tính năng — trạm có thể đã dừng, thử lại hôm sau |
| `không kết nối được` | Mạng/timeout — kiểm tra mạng rồi chạy lại |
| `UNCONFIRMED` | Đã POST nhưng GET lại chưa thấy đã nhận — chạy mục 2 kiểm tra lại; nếu vẫn vậy, chạy `xingchi --debug-status` rồi gửi kết quả cho Muse xem server trả gì |
| `POST 409` | Server báo xung đột — thường là hôm nay đã nhận rồi; script tự GET lại 2 lần để xác nhận, nếu GET vẫn nói chưa nhận thì xem `xingchi --debug-status` |
| `sed: unknown option to 's'` khi cập nhật token ở mục 3 (bản ≤1.2.2) | Lệnh sửa file của bản cũ viết sai nên token mới không được lưu (dù vẫn báo thành công), token cũ còn lại nên số dư không hiện — cập nhật lên 1.2.3 rồi nhập lại token ở mục 3 |

## Nguồn tham khảo

- Quy trình GET → POST → GET và các trường trạng thái: README của
  https://github.com/L0NE-6/Xingchi-Daily (v1.0.0, 2026-11-24).
- Trang chủ: https://xingchiapi.com/home · Đăng nhập: https://xingchiapi.com/login

## Phiên bản

- **v1.2.4** (2026-12-02): sửa khung số dư in ra cả mã màu dạng chữ
  (`\033[36m`...) trên Termux — mã màu giờ dùng `$'\033...'` để ra ký tự ESC
  thật nên khung hiện đúng màu, không còn chữ mã lẫn trong khung.
- **v1.2.3** (2026-12-02): sửa lỗi mục 3 — cập nhật token bằng awk + file tạm
  thay cho lệnh sed viết sai (bản ≤1.2.2 báo lỗi `unknown option to 's'`,
  không lưu được token mới mà vẫn báo thành công nên số dư không hiện);
  kiểm tra đã lưu rồi mới báo thành công.
- **v1.2.2** (2026-12-02): số dư to, rõ ràng, dễ đọc — khung viền riêng ở đầu
  menu và cuối mục 8, "SỐ DƯ" đậm vàng, con số đậm xanh lá, định dạng số
  kiểu Việt Nam (`1.250,50`).
- **v1.2.1** (2026-12-02): số dư hiện ngay ở đầu menu — cache 5 phút, tự làm
  mới khi hết hạn (timeout 8s), lấy lỗi vẫn hiện số cũ, claim xong tự làm
  mới số dư.
- **v1.2.0** (2026-12-02): xem số dư credit — mục 8 / `xingchi --balance`
  (GET `/api/v1/auth/me`, endpoint đã kiểm chứng tồn tại), mục 1/2 cũng hiện
  số dư nếu server trả trong kết quả check-in, `--debug-status` in thêm JSON
  `/auth/me`. Tên trường số dư thật (`balance`) chưa xác minh bằng token thật.
- **v1.1.2** (2026-12-02): xử lý POST 409 — GET lại 2 lần cách nhau 3 giây để
  xác nhận, đọc cả trường lồng trong `data` (bản JSON lồng nhau vẫn nhận
  đúng), lưu nguyên văn JSON vào `~/.cache/xingchi/last_response.json` khi
  chưa xác nhận được, thêm `xingchi --debug-status` để in JSON trạng thái
  (không chứa token) gửi cho Muse xem.
- **v1.1.1** (2026-12-02): sửa tên key token trong tài liệu — key đúng trên bản
  web hiện tại là `auth_token` (kiểm chứng từ file JS của trang), không phải
  `token` như tài liệu bên thứ ba ghi; thêm cách lấy token trên điện thoại
  bằng bookmarklet.
- **v1.1.0** (2026-12-02): tự cập nhật — mục 7 / `xingchi --update`, tải bản mới
  về file tạm, kiểm tra `bash -n` + khớp `APP_VERSION` rồi mới xóa bản cũ và
  thay bằng bản mới; `install.sh` xác minh phiên bản sau khi cài.
- **v1.0.0** (2026-12-01): menu claim đa tài khoản, GET → POST → GET có xác nhận,
  xem trạng thái riêng, thêm/xóa tài khoản, lịch sử claim, job tự động mỗi ngày.
