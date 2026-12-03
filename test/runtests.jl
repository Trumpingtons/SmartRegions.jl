using SmartRegions, Test, Graphs, SparseArrays

@testset "SmartRegions" begin
	@testset "UTM zones" begin
		# Sydney lies in zone 56 south, New York in 18 north and London in 30 north
		@test [utmzone(151.2093, -33.8675), utmzone(-74.006, 40.7128), utmzone(-0.1276, 51.5072)] == ["EPSG:32756", "EPSG:32618", "EPSG:32630"]
	end

	@testset "A page whose features hold the end tag of a script" begin
		features = tempname() * ".geojson"
		write(features, """{"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {"name": "</script><b>"}, "geometry": {"type": "Point", "coordinates": [151.2, -33.9]}}]}""")
		page = googlemap("A <Test> Page", 151.2, -33.9; features, column = "name", key = "KEY")
		text = read(page, String)
		@test (count("<script", text), count("</script>", text), occursin("key=KEY&", text), occursin("<title>A &lt;Test&gt; Page</title>", text)) == (3, 3, true, true)
	end

	@testset "The area of Overture Maps" begin
		@test_throws ArgumentError overture(nothing, "building")
		@test_throws ArgumentError overture(nothing, "building"; box = (0, 0, 1, 1), within = (0, 0, 100))
	end

	@testset "Requests refused before they are sent" begin
		@test_throws ArgumentError mapillary_near(nothing, 4.8932, 52.3731, 600; token = "T")  # more than 500 m
		@test_throws ArgumentError mapillary_images(nothing, (4.0, 52.0, 6.0, 53.0); token = "T")  # 2 square degrees
		@test_throws ArgumentError mapillary_image(nothing, "Dam Square", 4.8932, 52.3731; token = "T")
		@test_throws ArgumentError opentopography_dem((-123.0, 37.0, -122.0, 38.0), "USGS1m"; folder = mktempdir(), key = "K")  # about 9,800 km², more than 250
		@test_throws ArgumentError commuting_flows(nothing, "rome"; folder = mktempdir())  # no source of commuters for Rome
		@test_throws ArgumentError trip_flows(nothing, "paris"; folder = mktempdir())
		@test_throws ArgumentError traffic_counts(nothing, "tokyo"; folder = mktempdir())
	end

	@testset "Fastest routes on a network of four nodes" begin
		# 1 → 2 takes 60 s over 100 m, 2 → 3 120 s over 200 m, and 1 → 3 directly 300 s over 250 m; nothing leaves 3 or reaches 4
		g = SimpleDiGraph(4)
		add_edge!(g, 1, 2); add_edge!(g, 2, 3); add_edge!(g, 1, 3)
		net = (; g, seconds = sparse([1, 2, 1], [2, 3, 3], [60.0, 120.0, 300.0], 4, 4), metres = sparse([1, 2, 1], [2, 3, 3], [100.0, 200.0, 250.0], 4, 4))
		@test fastest_route(net, 1, 3) == ([1, 2, 3], 3.0, 0.3)  # through 2: 180 s, 300 m, against 300 s by the direct edge
		minutes, km = travel_matrix(net, [1, 3, 4])
		@test (minutes, km) == ([0.0 3.0 Inf; Inf 0.0 Inf; Inf Inf 0.0], [0.0 0.3 Inf; Inf 0.0 Inf; Inf Inf 0.0])
	end

	@testset "Webster's timings of a junction of two phases" begin
		# North, east, south and west: two axes, two phases
		@test signal_phases([0, 90, 180, 270]) == [1, 2, 1, 2]
		@test signal_phases([10, 185, 95]) == [1, 1, 2]
		# Flows 600 and 450 an hour on one lane each, 1800 an hour: y = 1/3 and 1/4, Y = 7/12, L = 8 s,
		# C₀ = (1.5 × 8 + 5) / (5/12) = 40.8 s, greens 32.8 × 4/7 and 32.8 × 3/7, x = Y C / (C − L) on both
		w = webster([600, 450], [1800, 1800], [1, 2]; lost = 4)
		@test w.cycle ≈ 40.8 && w.optimum ≈ 40.8 && w.lost == 8 && w.critical ≈ 7 / 12
		@test w.green ≈ [32.8 * 4 / 7, 32.8 * 3 / 7]
		@test w.saturation_degree ≈ fill(7 / 12 * 40.8 / 32.8, 2)
		@test w.delay ≈ [12.837667774104382, 16.649222035659918]  # Webster's formula, computed apart
		# Y of 1 or more: no optimum, the longest cycle and no delay that can be served
		v = webster([1200, 900], [1800, 1800], [1, 2]; longest = 120)
		@test v.optimum == Inf && v.cycle == 120 && all(isinf, v.delay)
	end

	@testset "A triangular fundamental diagram recovered" begin
		# Flow 400 an hour a point of occupancy up to 16%, then falling 200 a point: capacity 6400, jam at 48%
		k = collect(0.5:0.25:40)
		q = [x <= 16 ? 400x : 6400 - 200(x - 16) for x in k]
		fd = fundamental_diagram(k, q; grid = 400)
		@test isapprox(fd.critical, 16; atol = 0.1) && isapprox(fd.capacity, 6400; rtol = 0.01)
		@test isapprox(fd.free, 400; rtol = 0.01) && isapprox(fd.congested, -200; rtol = 0.02) && isapprox(fd.jam, 48; atol = 0.5)
		@test fd.n == length(k) && fd.congested_share ≈ count(>(fd.critical), k) / length(k)
	end
end
