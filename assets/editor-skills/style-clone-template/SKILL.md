---
name: style-clone-template
description: Trích xuất StyleProfile từ video tham chiếu, dựng bố cục từ TemplateDescriptor nhiều slot và nhân bản style có kiểm soát trong 1 AgentTurn bảo toàn Clip Lock.
---

# Style Clone & Template Workflow (`v2.2+`)
1. Tìm mẫu hoặc style sẵn có bằng `search_resources` (`kind: "template"` hoặc `"style_profile"`), hoặc trích xuất mới từ video tham chiếu bằng `extract_video_style` rồi liệt kê bằng `list_style_profiles`.
2. Kiểm tra slot bắt buộc và hướng dẫn style của resource qua `get_resource_manifest(asset_id: ...)`.
3. Gọi `get_project` xác định các clip/track đã khóa (`isLocked == true`), tuyệt đối tôn trọng không sửa đè clip đã khóa.
4. Dựng cấu trúc slot bằng `apply_template` (nếu áp dụng mẫu) rồi chạy dry-run `plan_style_clone(style_id: ..., expected_revision: ...)` để xem diff 5 lớp (`Pacing`, `Transitions`, `Color`, `Audio`, `Captions`).
5. Xác nhận thực thi qua `apply_style_clone` trong 1 `AgentTurn` (hỗ trợ hoàn tác trọn gói `⌘Z`) và kiểm tra bằng `preview_timeline_strip`.
