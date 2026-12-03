---
name: google-media-studio
description: Tạo/chỉnh sửa ảnh bằng Gemini Nano Banana 2.1 (tối đa 14 ảnh tham chiếu) và video chuyển động 3-15s bằng Omni 1.2 Flash (first/last frame) hoặc phối hợp Flow Inbox, lưu thẳng vào dự án trong 1 AgentTurn.
---

# Dual-Mode Google Media Studio (`v2.3+`)
1. Gọi `get_project` để lấy tỷ lệ khung (`16:9` / `9:16`) và xác định clip tham chiếu trên timeline (`clip_id`) nếu cần giữ đồng nhất nhân vật hoặc chuyển tiếp khung hình.
2. Tạo/sửa ảnh minh họa chất lượng cao với `generate_google_image(prompt: "...", model: "gemini-nano-banana-2.1", aspect_ratio: "...", resolution: "1K", reference_clip_ids: [...], place_at: ...)` (hỗ trợ tối đa `14` ảnh tham chiếu).
3. Tạo hoặc nối tiếp video `3–15s` với `generate_google_video(prompt: "...", aspect_ratio: "...", resolution: "720p", duration_sec: 5, first_frame_clip_id: ..., last_frame_clip_id: ..., place_at: ...)` *(mặc định `720p` để tối ưu chi phí; tối đa `10s` khi dùng 2 khung hình đầu/cuối hoặc extend)*.
4. Nếu người dùng vừa tải media từ **Google Flow Companion Bridge** vào `Flow Inbox`, gọi `list_media` để lấy ngay `asset_id` mới nhất và đặt lên B-roll bằng `insert_broll_overlay`, kiểm chứng qua `preview_timeline_strip`.
