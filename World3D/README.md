# DLife 3D map prototype — Cần Thơ

Prototype branch: `feature/osm-isometric-prototype`

## Khu vực thử nghiệm

- Tâm: `10.039201113512261, 105.7768454760572`
- Phạm vi: khoảng 400 × 400 m (bán kính 200 m quanh tâm)
- Phạm vi: 400 × 400 m (200 m mỗi hướng tính từ tâm).
- Nguồn dữ liệu bản đồ: OpenStreetMap Overpass API.
- Nguồn cao độ: AWS Terrain Tiles (Terrarium PNG), giải mã RGB thành mét cao độ; lưới địa hình 100 × 100 ô.
- Độ chênh cao hiển thị hiện được phóng đại 3 lần để dễ quan sát; cao độ DEM gốc vẫn là dữ liệu tham chiếu.
- Dữ liệu dùng: footprint nhà theo từng OSM way, đường, một số vùng cây xanh/mặt nước.
- Công trình giữ OSM way ID và tags trong metadata. Footprint không bị thay bằng mẫu nhà ngẫu nhiên.
- Chiều cao ưu tiên tag `height`, tiếp theo `building:levels`; chỉ khi thiếu mới dùng chiều cao suy luận 5.5 m.

## Chạy thử

1. Pull branch này.
2. Mở thư mục dự án bằng Godot 4.6.
3. Mở `World3D/MapPrototype.tscn`.
4. Nhấn **F6** (Run Current Scene). Cần kết nối Internet để tải dữ liệu OSM.
5. Dùng WASD hoặc phím mũi tên để di chuyển; camera orthographic isometric bám theo nhân vật.

Scene prototype độc lập, không thay main scene 2D và không sửa hệ thống multiplayer hiện tại. Đây là lát cắt kiểm tra địa hình/công trình/camera, chưa phải server multiplayer 3D.

## Kiến trúc hiện tại

- Mesh địa hình được dựng từ mẫu cao độ Terrarium, có collision; đường, vùng phủ và chân công trình bám theo cao độ địa hình.
- Mesh công trình được dựng trực tiếp từ polygon OSM bằng code.
- Không dùng PNG/JPG texture cho map. Shader tạo pattern vật liệu từ UV (gạch, mái, bề mặt đường/đất).
- Mỗi công trình có node riêng, metadata `osm_id` và `osm_tags`.
- Collision tĩnh tạo từ mesh footprint đã extrude.
- Khi OSM không truy cập được, scene báo lỗi thay vì tự sinh nhà giả.

## Attribution

© OpenStreetMap contributors — https://www.openstreetmap.org/copyright

Elevation tiles: AWS Open Data Terrain Tiles / Tilezen Terrarium. Dữ liệu tổng hợp từ các nguồn DEM; xem https://github.com/tilezen/joerd/blob/master/docs/attribution.md
