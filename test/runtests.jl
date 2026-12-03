using SmartRegions, Test, Graphs, SparseArrays, Dates, JuMP, HiGHS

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

	@testset "Price's parameters of a day's load" begin
		# 10 kW until 5:00 and from 19:00, 40 at 6:00, 100 from 7:00 to 17:00, 70 at 18:00: near-base 10, near-peak 100,
		# high load above 55 from 7:00 to 18:00, close to base below 14.5 until 5:00 and from 19:00; a day of 10 hours is left out
		load = [fill(10.0, 6); 40.0; fill(100.0, 11); 70.0; fill(10.0, 5); fill(50.0, 10)]
		time = [DateTime(2017, 3, 6) + Hour(h) for h in 0:33]
		s = load_shape(time, load)
		@test (s.day, s.near_base, s.near_peak, s.mean, s.high_load_hours, s.rise, s.fall) == ([Date(2017, 3, 6)], [10.0], [100.0], [55.0], [12], [2.0], [1.0])
	end

	@testset "A time-of-week-and-temperature model recovered" begin
		# Five weeks from Monday; the load of each hour of the week plus slopes 2, -1 and 3 kW a degree below 10 °C,
		# from 10 to 20 and above 20, with temperatures from -5 to 34 °C that differ between the weeks at each hour
		time = [DateTime(2017, 1, 2) + Hour(i) for i in 0:5*168-1]
		T = [mod(7i, 40) - 5.0 for i in 0:5*168-1]
		week = [50.0 + (h - 1) % 24 + 10 * ((h - 1) ÷ 24 >= 5) for h in 1:168]
		load = [week[(i % 168) + 1] + 2min(T[i+1], 10) - clamp(T[i+1] - 10, 0, 10) + 3max(T[i+1] - 20, 0) for i in 0:5*168-1]
		model = towt_fit(time, T, load; bins = [10, 20])
		@test model.week ≈ week && model.slopes ≈ [2, -1, 3] && model.n == 840
		@test towt_predict(model, time[1:3], [missing, 0.0, 25.0]) ≈ [NaN, 51.0, 52.0 + 20 - 10 + 15] nans = true
	end

	@testset "NMBE and CV(RMSE)" begin
		# Errors -2, 2 and 3 on a mean of 20: NMBE 100 × 3 / 60, CV(RMSE) 100 × √(17/3) / 20; the missing pair is left out
		m = baseline_metrics([10, 20, 30, missing], [12, 18, 27, 5])
		@test m.nmbe ≈ 5 && m.cvrmse ≈ 5sqrt(17 / 3) && m.n == 3
	end

	@testset "Daily and seasonal variations of a heat load" begin
		# A day of 12 hours at 10 and 12 at 30 (mean 20), a day at 40, and 5 hours of a third day, left out: heat 1440,
		# 120 above the daily means, and 24 × 10 above the mean of 30 of the two days
		load = [fill(10.0, 12); fill(30.0, 12); fill(40.0, 24); fill(99.0, 5)]
		time = [DateTime(2017, 1, 9) + Hour(h) for h in 0:52]
		v = heat_variations(time, load)
		@test (v.daily, v.seasonal, v.mean, v.peak, v.heat, v.days) == (1 / 12, 1 / 6, 30.0, 40.0, 1440.0, 2)
	end

	@testset "A battery run by self-consumption" begin
		# 10 kWh and 4 kW, 80% each way, empty at the start: charged 4 kW in each of two sunny hours (3.2 and 6.4 kWh
		# stored), then 4 kW out (5 kWh taken) and the 1.4 kWh left, which gives 1.12 kW
		b = battery_selfuse([2, 2, 8, 8], [8, 8, 0, 0]; capacity = 10, power = 4, efficiency = 0.8, initial = 0)
		@test isapprox([b.charge b.discharge b.soc b.grid], [4 0 3.2 -2; 4 0 6.4 -2; 0 4 1.4 4; 0 1.12 0 6.88]; atol = 1e-12)
	end

	@testset "A battery that shaves the peak" begin
		# Loads 10, 10, 10 and 40 kW, no solar output, 30 kWh and 20 kW, lossless and empty: the battery gives its
		# 20 kW in the last hour, charged from the grid before, so the peak is 20 rather than the 17.5 of an unlimited power
		b = battery_peakshave([10, 10, 10, 40], zeros(4); capacity = 30, power = 20, efficiency = 1, initial = 0)
		@test isapprox([b.peak, maximum(b.grid), b.discharge[4], sum(b.charge)], fill(20, 4); atol = 1e-6)
	end
end
