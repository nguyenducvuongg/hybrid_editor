---
name: ai-audio-studio
description: Tạo giọng đọc thuyết minh từ phụ đề tiếng Việt (-16 LUFS), sinh nhạc nền sạch bản quyền (ACE-Step 1.5 MIT / Lyria 3.5) và hiệu ứng âm thanh (Stable Audio Open 1.0) kèm auto-ducking trong 1 AgentTurn.
---

# AI Audio Studio (`v2.3+`)
1. Gọi `get_project` kiểm tra phụ đề/transcript trên timeline (nếu chưa có thoại, chạy `transcribe_aroll(language: "vi")` trước).
2. Sinh giọng đọc đồng bộ phụ đề bằng `generate_voiceover_from_captions(sync_mode: "strict_sync", voice: "vi-VN", auto_duck_bgm: true)` để chuẩn hóa về `-16 LUFS` và đặt lên track thoại.
3. Sinh nhạc nền thương mại an toàn bằng `generate_bgm(prompt: "...", backend: "ace_step_15", duration_sec: ..., auto_duck_bgm: true)` (hoặc `lyria_35` nếu máy RAM hạn chế và đã cấu hình Gemini key).
4. Tạo tiếng động chuyển cảnh / điểm nhấn bằng `generate_sfx(prompt: "whoosh transition", align_time: ..., tags: ["whoosh"])`, đồng thời dùng `beat_sync_cuts` và `auto_duck_bgm` nếu cần khớp nhịp mượt hơn.
5. Mọi tệp sinh ra lưu tại `<Project>/Generated Media/Audio/` + `AssetRegistry`, hoàn tác trọn gói 1 bước `⌘Z`.
