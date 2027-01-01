extends Node3D

# Small real-world OSM prototype centered on the user's selected point in Can Tho.
# Coordinates and footprints come from OpenStreetMap; missing building heights are inferred.
const OVERPASS_URL := "https://overpass-api.de/api/interpreter"
const TERRARIUM_URL := "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/%d/%d/%d.png"
const DEM_ZOOM := 15
const TERRAIN_CELLS := 100
const TERRAIN_EXAGGERATION := 3.0
const OSM_ATTRIBUTION := "© OpenStreetMap contributors"
const METERS_PER_DEG_LAT := 110540.0
const METERS_PER_DEG_LON := 111320.0

@export var center_latitude := 10.039201113512261
@export var center_longitude := 105.7768454760572
@export_range(50.0, 500.0, 10.0) var half_extent_m := 200.0
@export var request_on_start := true

var _http: HTTPRequest
var _dem_tiles: Dictionary = {}
var _dem_pending := 0
var _dem_failed := false
var _center_elevation := 0.0
var _status: Label
var _player: Node3D
var _camera: Camera3D
var _world_root: Node3D
var _building_count := 0
var _road_count := 0
var _feature_materials: Dictionary = {}


func _ready() -> void:
	_build_environment()
	_build_ground()
	_build_player()
	_build_hud()
	_http = HTTPRequest.new()
	_http.timeout = 90.0
	add_child(_http)
	_http.request_completed.connect(_on_osm_request_completed)
	if request_on_start:
		_request_dem_tiles()


func _process(delta: float) -> void:
	if not is_instance_valid(_player):
		return
	var direction := Vector2.ZERO
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		direction.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		direction.y += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		direction.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		direction.x += 1.0
	if direction.length_squared() > 1.0:
		direction = direction.normalized()
	_player.position.x += direction.x * 7.0 * delta
	_player.position.z += direction.y * 7.0 * delta
	_player.position.x = clampf(_player.position.x, -half_extent_m, half_extent_m)
	_player.position.z = clampf(_player.position.z, -half_extent_m, half_extent_m)
	var target_ground_y := _terrain_height_local(_player.position.x, _player.position.z)
	# Smooth the vertical follow so DEM pixel variations do not make the avatar bounce.
	_player.position.y = move_toward(_player.position.y, target_ground_y, 1.8 * delta)
	if is_instance_valid(_camera):
		_camera.global_position = _player.global_position + Vector3(24.0, 30.0, 24.0)
		_camera.look_at(_player.global_position + Vector3(0.0, 1.0, 0.0), Vector3.UP)


func _build_environment() -> void:
	var light := DirectionalLight3D.new()
	light.name = "Sun"
	light.rotation_degrees = Vector3(-52.0, -35.0, 0.0)
	light.light_energy = 1.15
	light.shadow_enabled = true
	add_child(light)
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = Sky.new()
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.36, 0.59, 0.78)
	sky_material.sky_horizon_color = Color(0.78, 0.85, 0.86)
	sky_material.ground_bottom_color = Color(0.18, 0.24, 0.22)
	sky_material.ground_horizon_color = Color(0.68, 0.72, 0.65)
	environment.sky.sky_material = sky_material
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.72, 0.79, 0.82)
	environment.ambient_light_energy = 0.65
	var world := WorldEnvironment.new()
	world.environment = environment
	add_child(world)


func _build_ground() -> void:
	_world_root = Node3D.new()
	_world_root.name = "GeneratedOSMWorld"
	add_child(_world_root)


func _request_dem_tiles() -> void:
	_set_status("Đang tải dữ liệu địa hình DEM…")
	var north := center_latitude + half_extent_m / METERS_PER_DEG_LAT
	var south := center_latitude - half_extent_m / METERS_PER_DEG_LAT
	var west := center_longitude - half_extent_m / (METERS_PER_DEG_LON * cos(deg_to_rad(center_latitude)))
	var east := center_longitude + half_extent_m / (METERS_PER_DEG_LON * cos(deg_to_rad(center_latitude)))
	var top_left := _lat_lon_to_tile(north, west)
	var bottom_right := _lat_lon_to_tile(south, east)
	var min_x := int(floor(top_left.x))
	var max_x := int(floor(bottom_right.x))
	var min_y := int(floor(top_left.y))
	var max_y := int(floor(bottom_right.y))
	for ty in range(min_y, max_y + 1):
		for tx in range(min_x, max_x + 1):
			var request := HTTPRequest.new()
			request.timeout = 45.0
			add_child(request)
			request.request_completed.connect(_on_dem_tile_completed.bind(tx, ty, request))
			_dem_pending += 1
			var url := TERRARIUM_URL % [DEM_ZOOM, tx, ty]
			var error := request.request(url)
			if error != OK:
				_dem_pending -= 1
				_dem_failed = true
				request.queue_free()
	if _dem_pending == 0:
		_finish_dem_loading()


func _on_dem_tile_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray, tile_x: int, tile_y: int, request: HTTPRequest) -> void:
	if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
		var tile_image := Image.new()
		if tile_image.load_png_from_buffer(body) == OK:
			_dem_tiles["%d_%d" % [tile_x, tile_y]] = tile_image
		else:
			_dem_failed = true
	else:
		_dem_failed = true
	_dem_pending -= 1
	request.queue_free()
	if _dem_pending <= 0:
		_finish_dem_loading()


func _finish_dem_loading() -> void:
	if _dem_tiles.is_empty():
		_dem_failed = true
		_center_elevation = 0.0
	else:
		_center_elevation = _sample_dem_elevation(center_latitude, center_longitude)
	_build_terrain_mesh()
	if _dem_failed:
		_set_status("Không tải đủ DEM; đang dùng mặt phẳng dự phòng. Tiếp tục tải OSM…")
	else:
		_set_status("Đã tải DEM địa hình • độ cao hiển thị phóng đại %.1fx • đang tải OSM…" % TERRAIN_EXAGGERATION)
	_request_osm_data()


func _lat_lon_to_tile(lat: float, lon: float) -> Vector2:
	var n := pow(2.0, float(DEM_ZOOM))
	var lat_rad := deg_to_rad(clampf(lat, -85.0, 85.0))
	var x := (lon + 180.0) / 360.0 * n
	var y := (1.0 - asinh(tan(lat_rad)) / PI) * 0.5 * n
	return Vector2(x, y)


func _sample_dem_elevation(lat: float, lon: float) -> float:
	var tile_position := _lat_lon_to_tile(lat, lon)
	var tile_x := int(floor(tile_position.x))
	var tile_y := int(floor(tile_position.y))
	var key := "%d_%d" % [tile_x, tile_y]
	if not _dem_tiles.has(key):
		return _center_elevation
	var image: Image = _dem_tiles[key]
	# Bilinear sampling avoids abrupt one-pixel height steps while walking.
	var fx := clampf((tile_position.x - tile_x) * image.get_width() - 0.5, 0.0, float(image.get_width() - 1))
	var fy := clampf((tile_position.y - tile_y) * image.get_height() - 0.5, 0.0, float(image.get_height() - 1))
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var x1 := mini(x0 + 1, image.get_width() - 1)
	var y1 := mini(y0 + 1, image.get_height() - 1)
	var tx := fx - float(x0)
	var ty := fy - float(y0)
	var h00 := _decode_terrarium(image.get_pixel(x0, y0))
	var h10 := _decode_terrarium(image.get_pixel(x1, y0))
	var h01 := _decode_terrarium(image.get_pixel(x0, y1))
	var h11 := _decode_terrarium(image.get_pixel(x1, y1))
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), ty)


func _decode_terrarium(color: Color) -> float:
	return round(color.r * 255.0) * 256.0 + round(color.g * 255.0) + color.b * 255.0 / 256.0 - 32768.0


func _terrain_height_local(x: float, z: float) -> float:
	if _dem_tiles.is_empty():
		return 0.0
	var lat := center_latitude - z / METERS_PER_DEG_LAT
	var lon := center_longitude + x / (METERS_PER_DEG_LON * cos(deg_to_rad(center_latitude)))
	return (_sample_dem_elevation(lat, lon) - _center_elevation) * TERRAIN_EXAGGERATION


func _build_terrain_mesh() -> void:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cells := TERRAIN_CELLS
	var step := (half_extent_m * 2.0) / float(cells)
	for iz in range(cells):
		for ix in range(cells):
			var x0 := -half_extent_m + ix * step
			var x1 := x0 + step
			var z0 := -half_extent_m + iz * step
			var z1 := z0 + step
			var a := Vector3(x0, _terrain_height_local(x0, z0), z0)
			var b := Vector3(x1, _terrain_height_local(x1, z0), z0)
			var c := Vector3(x1, _terrain_height_local(x1, z1), z1)
			var d := Vector3(x0, _terrain_height_local(x0, z1), z1)
			# Clockwise from above so generated normals face upward.
			tool.set_uv(Vector2(0, 0)); tool.add_vertex(a)
			tool.set_uv(Vector2(1, 1)); tool.add_vertex(c)
			tool.set_uv(Vector2(1, 0)); tool.add_vertex(b)
			tool.set_uv(Vector2(0, 0)); tool.add_vertex(a)
			tool.set_uv(Vector2(0, 1)); tool.add_vertex(d)
			tool.set_uv(Vector2(1, 1)); tool.add_vertex(c)
	tool.generate_normals()
	var terrain := MeshInstance3D.new()
	terrain.name = "DEM_Terrain_400m"
	terrain.mesh = tool.commit()
	var terrain_material := StandardMaterial3D.new()
	terrain_material.albedo_color = Color(0.48, 0.61, 0.43)
	terrain_material.roughness = 1.0
	terrain_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	terrain.material_override = terrain_material
	_world_root.add_child(terrain)
	# Opaque safety floor beneath DEM: the world never renders as an empty void.
	var safety_floor := MeshInstance3D.new()
	safety_floor.name = "GroundSafetyFallback"
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = Vector2(half_extent_m * 2.0, half_extent_m * 2.0)
	safety_floor.mesh = floor_mesh
	safety_floor.position.y = -2.0
	var floor_material := StandardMaterial3D.new()
	floor_material.albedo_color = Color(0.48, 0.61, 0.43)
	floor_material.roughness = 1.0
	floor_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	safety_floor.material_override = floor_material
	_world_root.add_child(safety_floor)
	var body := StaticBody3D.new()
	body.name = "TerrainCollision"
	var collision := CollisionShape3D.new()
	collision.shape = terrain.mesh.create_trimesh_shape()
	body.add_child(collision)
	_world_root.add_child(body)


func _build_player() -> void:
	_player = Node3D.new()
	_player.name = "ChibiTestPlayer"
	_player.position = Vector3.ZERO
	add_child(_player)
	var body := MeshInstance3D.new()
	var body_mesh := CapsuleMesh.new()
	body_mesh.radius = 0.48
	body_mesh.height = 1.25
	body.mesh = body_mesh
	body.position.y = 0.78
	body.material_override = _make_material(Color(0.27, 0.53, 0.78), "cloth")
	_player.add_child(body)
	var head := MeshInstance3D.new()
	var head_mesh := SphereMesh.new()
	head_mesh.radius = 0.62
	head_mesh.height = 1.18
	head.mesh = head_mesh
	head.position = Vector3(0.0, 1.82, 0.0)
	head.material_override = _make_material(Color(0.94, 0.73, 0.55), "skin")
	_player.add_child(head)
	var hair := MeshInstance3D.new()
	var hair_mesh := SphereMesh.new()
	hair_mesh.radius = 0.64
	hair_mesh.height = 0.48
	hair.mesh = hair_mesh
	hair.position = Vector3(0.0, 2.22, -0.06)
	hair.material_override = _make_material(Color(0.20, 0.13, 0.10), "hair")
	_player.add_child(hair)
	_camera = Camera3D.new()
	_camera.name = "IsometricCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.size = 38.0
	_camera.position = Vector3(24.0, 30.0, 24.0)
	_camera.current = true
	_player.add_child(_camera)
	_camera.position = Vector3(24.0, 30.0, 24.0)
	_camera.look_at(Vector3(0.0, 1.0, 0.0), Vector3.UP)


func _build_hud() -> void:
	var canvas := CanvasLayer.new()
	canvas.name = "PrototypeHUD"
	add_child(canvas)
	var label := Label.new()
	label.position = Vector2(16.0, 14.0)
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Color(0.12, 0.16, 0.18))
	label.text = "DLife 3D • Cần Thơ | WASD di chuyển | Camera isometric"
	canvas.add_child(label)
	_status = Label.new()
	_status.position = Vector2(16.0, 42.0)
	_status.add_theme_font_size_override("font_size", 15)
	_status.add_theme_color_override("font_color", Color(0.12, 0.16, 0.18))
	_status.text = "Đang tải dữ liệu OpenStreetMap…"
	canvas.add_child(_status)


func _request_osm_data() -> void:
	var lat_delta := half_extent_m / METERS_PER_DEG_LAT
	var lon_delta := half_extent_m / (METERS_PER_DEG_LON * cos(deg_to_rad(center_latitude)))
	var south := center_latitude - lat_delta
	var north := center_latitude + lat_delta
	var west := center_longitude - lon_delta
	var east := center_longitude + lon_delta
	var bbox := "(%.7f,%.7f,%.7f,%.7f)" % [south, west, north, east]
	var query := '[out:json][timeout:60];(way["building"]' + bbox + ';way["highway"]' + bbox + ';way["landuse"]' + bbox + ';way["natural"="water"]' + bbox + ';);out body geom;'
	var headers := PackedStringArray(["Content-Type: application/x-www-form-urlencoded", "User-Agent: ProjectDLife-OSM-Prototype/1.0"])
	var error := _http.request(OVERPASS_URL, headers, HTTPClient.METHOD_POST, "data=" + query.uri_encode())
	if error != OK:
		_set_status("Không gửi được yêu cầu OSM: " + error_string(error))


func _on_osm_request_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
		_set_status("Không tải được OSM (HTTP %d). Kiểm tra Internet rồi chạy lại." % response_code)
		return
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not (parsed is Dictionary) or not parsed.has("elements"):
		_set_status("Dữ liệu OSM trả về không hợp lệ.")
		return
	for element in parsed["elements"]:
		if not (element is Dictionary):
			continue
		var tags: Dictionary = element.get("tags", {})
		var geometry: Array = element.get("geometry", [])
		if geometry.size() < 2:
			continue
		if tags.has("building") and str(tags["building"]) != "no":
			_add_building(int(element.get("id", 0)), tags, geometry)
		elif tags.has("highway"):
			_add_road(tags, geometry)
		elif tags.get("landuse", "") in ["grass", "forest", "meadow", "recreation_ground", "village_green"]:
			_add_area(geometry, _make_material(Color(0.39, 0.59, 0.39), "park"), 0.01)
		elif tags.get("natural", "") == "water":
			_add_area(geometry, _make_material(Color(0.28, 0.58, 0.68), "water"), 0.025)
	_set_status("OSM đã tải • %d công trình • %d đoạn đường\n%s" % [_building_count, _road_count, OSM_ATTRIBUTION])
	_export_generated_glb()


func _add_building(osm_id: int, tags: Dictionary, geometry: Array) -> void:
	var footprint := _geometry_to_local(geometry)
	if footprint.size() < 3:
		return
	if footprint[0].distance_squared_to(footprint[footprint.size() - 1]) < 0.01:
		footprint.remove_at(footprint.size() - 1)
	if footprint.size() < 3:
		return
	var height := 5.5
	if tags.has("height"):
		height = maxf(2.8, _parse_measure(str(tags["height"]), height))
	elif tags.has("building:levels"):
		height = maxf(2.8, _parse_measure(str(tags["building:levels"]), 2.0) * 3.0)
	var node := Node3D.new()
	node.name = "OSM_Building_%d" % osm_id
	node.set_meta("osm_id", osm_id)
	node.set_meta("osm_tags", tags)
	_world_root.add_child(node)
	var walls := _make_walls(footprint, height)
	var wall_instance := MeshInstance3D.new()
	wall_instance.name = "ProceduralWalls"
	wall_instance.mesh = walls
	wall_instance.material_override = _make_material(_building_color(tags), "brick")
	node.add_child(wall_instance)
	var roof := _make_roof(footprint, height)
	var roof_instance := MeshInstance3D.new()
	roof_instance.name = "ProceduralRoof"
	roof_instance.mesh = roof
	roof_instance.material_override = _make_material(_roof_color(tags), "roof")
	node.add_child(roof_instance)
	var combined := ArrayMesh.new()
	# Static collision is generated from the actual extruded footprint, not a generic building proxy.
	var collision_source := _make_building_collision_mesh(footprint, height)
	if collision_source != null:
		var body := StaticBody3D.new()
		body.name = "BuildingCollision"
		var shape := CollisionShape3D.new()
		shape.shape = collision_source.create_trimesh_shape()
		body.add_child(shape)
		node.add_child(body)
	_building_count += 1


func _make_walls(points: PackedVector2Array, height: float) -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var distance_along := 0.0
	for i in range(points.size()):
		var a := points[i]
		var b := points[(i + 1) % points.size()]
		var length := a.distance_to(b)
		var base_a := _terrain_height_local(a.x, a.y)
		var base_b := _terrain_height_local(b.x, b.y)
		var a0 := Vector3(a.x, base_a, a.y)
		var b0 := Vector3(b.x, base_b, b.y)
		var a1 := Vector3(a.x, base_a + height, a.y)
		var b1 := Vector3(b.x, base_b + height, b.y)
		tool.set_uv(Vector2(distance_along * 0.45, 0.0)); tool.add_vertex(a0)
		tool.set_uv(Vector2((distance_along + length) * 0.45, 0.0)); tool.add_vertex(b0)
		tool.set_uv(Vector2((distance_along + length) * 0.45, height * 0.45)); tool.add_vertex(b1)
		tool.set_uv(Vector2(distance_along * 0.45, 0.0)); tool.add_vertex(a0)
		tool.set_uv(Vector2((distance_along + length) * 0.45, height * 0.45)); tool.add_vertex(b1)
		tool.set_uv(Vector2(distance_along * 0.45, height * 0.45)); tool.add_vertex(a1)
		distance_along += length
	tool.generate_normals()
	return tool.commit()


func _make_roof(points: PackedVector2Array, height: float) -> ArrayMesh:
	var indices := Geometry2D.triangulate_polygon(points)
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(0, indices.size(), 3):
		for j in range(3):
			var p := points[indices[i + j]]
			tool.set_uv(Vector2(p.x * 0.7, p.y * 0.7))
			tool.add_vertex(Vector3(p.x, _terrain_height_local(p.x, p.y) + height, p.y))
	tool.generate_normals()
	return tool.commit()


func _make_building_collision_mesh(points: PackedVector2Array, height: float) -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(points.size()):
		var a := points[i]
		var b := points[(i + 1) % points.size()]
		var base_a := _terrain_height_local(a.x, a.y)
		var base_b := _terrain_height_local(b.x, b.y)
		var a0 := Vector3(a.x, base_a, a.y)
		var b0 := Vector3(b.x, base_b, b.y)
		var a1 := Vector3(a.x, base_a + height, a.y)
		var b1 := Vector3(b.x, base_b + height, b.y)
		tool.add_vertex(a0); tool.add_vertex(b0); tool.add_vertex(b1)
		tool.add_vertex(a0); tool.add_vertex(b1); tool.add_vertex(a1)
	var roof_indices := Geometry2D.triangulate_polygon(points)
	for i in range(0, roof_indices.size(), 3):
		for j in range(3):
			var p := points[roof_indices[i + j]]
			tool.add_vertex(Vector3(p.x, _terrain_height_local(p.x, p.y) + height, p.y))
	tool.generate_normals()
	return tool.commit()


func _add_road(tags: Dictionary, geometry: Array) -> void:
	var points := _geometry_to_local(geometry)
	if points.size() < 2:
		return
	var road_type := str(tags.get("highway", "residential"))
	var width := 3.2
	if road_type in ["primary", "secondary", "tertiary"]:
		width = 6.5
	elif road_type in ["trunk", "motorway"]:
		width = 8.0
	elif road_type in ["footway", "path", "cycleway"]:
		width = 1.3
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var direction := (b - a).normalized()
		var side := Vector2(-direction.y, direction.x) * width * 0.5
		var a1 := a + side
		var a2 := a - side
		var b1 := b + side
		var b2 := b - side
		for p in [a1, a2, b2, a1, b2, b1]:
			tool.set_uv(Vector2(p.x * 0.25, p.y * 0.25))
			tool.add_vertex(Vector3(p.x, _terrain_height_local(p.x, p.y) + 0.035, p.y))
	tool.generate_normals()
	var instance := MeshInstance3D.new()
	instance.name = "OSM_Road_%d" % _road_count
	instance.mesh = tool.commit()
	instance.material_override = _make_material(Color(0.27, 0.31, 0.32), "asphalt")
	_world_root.add_child(instance)
	_road_count += 1


func _add_area(geometry: Array, material: Material, y: float) -> void:
	var points := _geometry_to_local(geometry)
	if points.size() < 3:
		return
	if points[0].distance_squared_to(points[points.size() - 1]) < 0.01:
		points.remove_at(points.size() - 1)
	var indices := Geometry2D.triangulate_polygon(points)
	if indices.is_empty():
		return
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for index in indices:
		var p := points[index]
		tool.set_uv(Vector2(p.x * 0.2, p.y * 0.2))
		tool.add_vertex(Vector3(p.x, _terrain_height_local(p.x, p.y) + 0.04, p.y))
	tool.generate_normals()
	var instance := MeshInstance3D.new()
	instance.mesh = tool.commit()
	instance.material_override = material
	_world_root.add_child(instance)


func _geometry_to_local(geometry: Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in geometry:
		if not (point is Dictionary):
			continue
		var lat := float(point.get("lat", center_latitude))
		var lon := float(point.get("lon", center_longitude))
		var x := (lon - center_longitude) * METERS_PER_DEG_LON * cos(deg_to_rad(center_latitude))
		var z := -(lat - center_latitude) * METERS_PER_DEG_LAT
		result.append(Vector2(x, z))
	return result


func _parse_measure(value: String, fallback: float) -> float:
	var cleaned := value.strip_edges().to_lower().replace("meters", "").replace("meter", "").replace("m", "").strip_edges()
	if cleaned.is_valid_float():
		return float(cleaned)
	return fallback


func _building_color(tags: Dictionary) -> Color:
	var kind := str(tags.get("building", "yes"))
	if kind in ["commercial", "retail", "office"]:
		return Color(0.78, 0.66, 0.52)
	if kind in ["industrial", "warehouse"]:
		return Color(0.58, 0.62, 0.62)
	if kind in ["school", "university", "civic"]:
		return Color(0.78, 0.73, 0.60)
	return Color(0.83, 0.72, 0.59)


func _roof_color(tags: Dictionary) -> Color:
	var roof := str(tags.get("roof:material", ""))
	if roof in ["metal", "metal_sheet"]:
		return Color(0.40, 0.48, 0.51)
	if roof in ["concrete", "cement"]:
		return Color(0.58, 0.59, 0.54)
	return Color(0.55, 0.29, 0.22)


func _make_material(base: Color, pattern: String) -> ShaderMaterial:
	var key := pattern + "_" + base.to_html()
	if _feature_materials.has(key):
		return _feature_materials[key]
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;
uniform vec4 base_color : source_color = vec4(0.7, 0.6, 0.5, 1.0);
uniform int pattern_kind = 0;
varying vec2 surface_uv;
void vertex() {
	surface_uv = UV;
}
void fragment() {
	vec2 uv = surface_uv;
	float shade = 1.0;
	if (pattern_kind == 1) {
		vec2 brick = vec2(uv.x + mod(floor(uv.y * 2.2), 2.0) * 0.5, uv.y * 2.2);
		vec2 cell = abs(fract(brick) - 0.5);
		float mortar = 1.0 - smoothstep(0.035, 0.075, min(cell.x, cell.y));
		shade = mix(0.78, 1.0, mortar);
	} else if (pattern_kind == 2) {
		float tile_line = 1.0 - smoothstep(0.025, 0.055, abs(fract(uv.y * 3.0) - 0.5));
		shade = mix(0.84, 1.0, tile_line);
	} else if (pattern_kind == 3) {
		float grain = sin(uv.x * 18.0 + sin(uv.y * 7.0) * 1.8) * 0.035;
		shade = 1.0 + grain;
	} else if (pattern_kind == 4) {
		float speckle = fract(sin(dot(floor(uv * 35.0), vec2(12.9898, 78.233))) * 43758.5453);
		shade = 0.94 + speckle * 0.08;
	}
	ALBEDO = base_color.rgb * shade;
	ROUGHNESS = 0.88;
}
"""
	var material := ShaderMaterial.new()
	material.resource_name = "DLife_" + pattern
	material.shader = shader
	material.set_shader_parameter("base_color", base)
	var kind := 0
	match pattern:
		"brick": kind = 1
		"roof": kind = 2
		"wood": kind = 3
		"asphalt", "ground", "park", "water": kind = 4
	material.set_shader_parameter("pattern_kind", kind)
	_feature_materials[key] = material
	return material


func _set_status(message: String) -> void:
	if is_instance_valid(_status):
		_status.text = message
	print("[DLife 3D Map] ", message)


func _export_generated_glb() -> void:
	var output_directory := "user://GeneratedMap"
	var absolute_directory := ProjectSettings.globalize_path(output_directory)
	var directory_error := DirAccess.make_dir_recursive_absolute(absolute_directory)
	if directory_error != OK and directory_error != ERR_ALREADY_EXISTS:
		_set_status("Tải map xong nhưng không tạo được thư mục GLB: " + error_string(directory_error))
		return
	var export_root := Node3D.new()
	export_root.name = "CanThoOSM400m"
	var copied_world := _world_root.duplicate() as Node3D
	export_root.add_child(copied_world)
	_convert_export_materials(export_root)
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	var append_error := document.append_from_scene(export_root, state)
	if append_error != OK:
		export_root.free()
		_set_status("Tạo GLB thất bại: " + error_string(append_error))
		return
	var output_path := output_directory + "/can_tho_400m.glb"
	var write_error := document.write_to_filesystem(state, output_path)
	export_root.free()
	if write_error == OK:
		_set_status("OSM: %d công trình • %d đoạn đường\nĐã xuất GLB không texture: %s\n%s" % [_building_count, _road_count, output_path, OSM_ATTRIBUTION])
	else:
		_set_status("Tải map xong nhưng xuất GLB lỗi: " + error_string(write_error))


func _convert_export_materials(node: Node) -> void:
	if node is MeshInstance3D and node.material_override is ShaderMaterial:
		var source := node.material_override as ShaderMaterial
		var standard := StandardMaterial3D.new()
		standard.resource_name = source.resource_name
		var color: Variant = source.get_shader_parameter("base_color")
		if color is Color:
			standard.albedo_color = color
		standard.roughness = 0.88
		node.material_override = standard
	for child in node.get_children():
		_convert_export_materials(child)
