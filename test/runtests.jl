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

	@testset "Storms in a rainfall series" begin
		# Hourly rain, each value the rain of the hour ending at its time: 2 and 4 mm ending at 2:00 and 3:00; 1 mm at
		# 11:00, too little for a storm; 3 mm at 18:00, after six dry hours, which starts a storm, and 3 mm at 0:00, after
		# five, which joins it. The storms run from 1:00 to 3:00 and from 17:00 to 0:00, with centroids 4/6 of an hour
		# after 2:00 and 3 hours after 18:00
		time = [DateTime(2024, 1, 1) + Hour(h) for h in 1:24]
		rain = zeros(24); rain[[2, 3, 11, 18, 24]] = [2, 4, 1, 3, 3]
		e = storm_events(time, rain; dry = 6, least = 5)
		@test (e.start, e.stop, e.depth, e.peak, e.peak_time, e.centroid) == ([DateTime(2024, 1, 1, 1), DateTime(2024, 1, 1, 17)],
			[DateTime(2024, 1, 1, 3), DateTime(2024, 1, 2)], [6.0, 6.0], [4.0, 3.0], [DateTime(2024, 1, 1, 3), DateTime(2024, 1, 1, 18)],
			[DateTime(2024, 1, 1, 2, 40), DateTime(2024, 1, 1, 21)])
	end

	@testset "Quickflow above Hewlett and Hibbert's line" begin
		# 1 km², a line rising 0.5 m³/s an hour from 1 m³/s at 0:00: 1.5 m³/s above it for the hour ending at 1:00, 5,400 m³
		# or 5.4 mm, until the flow meets the line at 2:00; with no flow at the start, no quickflow
		time = [DateTime(2024, 1, 1) + Hour(h) for h in 0:5]
		q = event_quickflow(time, [1, 3, 2, 1.5, 1.5, 1.5], time[1], time[2]; area = 1, slope = 0.5)
		@test q == (; depth = 5.4, volume = 5400.0, peak = 3.0, time_of_peak = time[2], end_of_event = time[3])
		@test isnan(event_quickflow(time, [missing, 3, 2, 1, 1, 1], time[1], time[2]; area = 1).depth)
	end

	@testset "Curve numbers and the runoff equation" begin
		# 24 mm of rain and 10 mm of runoff: S = 5(24 + 20 − √(400 + 1200)) = 20 mm and CN = 25400/274; the runoff
		# equation gives back (24 − 4)²/(24 + 16) = 10 mm, and nothing for rain within the initial abstraction of 4 mm
		cn = curve_number(24, 10)
		@test cn == 25400 / 274 && curve_runoff(24, cn) ≈ 10 && curve_runoff(3, cn) == 0 && isnan(curve_number(5, 5))
	end

	@testset "Baseflow index and flashiness" begin
		# One pass with α = 0.5 over flows 1, 3, 1: quickflow 0.75 × 2 = 1.5 on the second day and none on the third,
		# baseflow 1, 1.5, 1 and index 3.5/5; a constant flow is all baseflow; flashiness (2 + 1 + 0)/(3 + 2 + 2)
		b = baseflow_index([1, 3, 1]; alpha = 0.5, passes = 1)
		@test (b.baseflow, b.index, baseflow_index(fill(2.0, 10)).index, flashiness([1, 3, 2, 2])) == ([1.0, 1.5, 1.0], 0.7, 1.0, 3 / 7)
	end

	@testset "Collections of a bin from its fullness" begin
		# Readings on 1, 2, 3, 4, 5, 7 and 8 January, given out of order: fullness 2, 4, 6, 1, 3, 8, 0. The falls on the 4th
		# (from 6) and the 8th (from 8) are the collections, 4 days apart; the rises 2, 2, 2 and 5 span 1 + 1 + 1 + 2 days, so
		# 11/5 a day; 6 and 8 are at the threshold of 6, 2 of the 7 readings
		day = Date(2020, 1, 1) .+ Day.([0, 1, 2, 3, 4, 6, 7])
		order = [7, 3, 5, 1, 6, 2, 4]
		x = bin_cycles(day[order], [2, 4, 6, 1, 3, 8, 0][order]; threshold = 6)
		@test (x.collections, x.before, x.days_between, x.days_full, x.share_full, x.rate) == ([Date(2020, 1, 4), Date(2020, 1, 8)], [6.0, 8.0], 4.0, 2, 2 / 7, 2.2)
	end

	@testset "A collection round by the nearest-neighbour rule and 2-opt" begin
		# From stop 1 the nearest-neighbour rule goes 1, 2, 3, 4 and back: 1 + 1 + 10 + 10 = 22 minutes. Of the six rounds
		# from stop 1, the shortest is 1, 2, 4, 3 and back: 1 + 2 + 2 + 2 = 7, which reversing stretches reaches; without
		# the return, 1, 2, 4, 3 is also the shortest path, 1 + 2 + 2 = 5, against 12 by the nearest-neighbour rule
		m = [0 1 5 5; 5 0 1 2; 2 5 0 10; 10 5 2 0]
		@test (collection_tour(m), collection_tour(m; closed = false)) == ((order = [1, 2, 4, 3], minutes = 7), (order = [1, 2, 4, 3], minutes = 5))
		@test_throws ErrorException collection_tour([0 Inf; 1 0])
	end

	@testset "World Mollweide" begin
		# x = 2√2 R λ cos θ / π and y = √2 R sin θ: at the equator and 180° x = 2√2 R; at the pole y = √2 R; where
		# sin φ = 1/2 + 1/π, 2θ + sin 2θ = π/2 + 1 gives θ = π/4, so at 90° x = y = R
		R = 6378137.0
		@test mollweide(0, 0) == (0.0, 0.0) && mollweide(180, 0)[1] ≈ 2√2 * R && mollweide(0, 90)[2] ≈ √2 * R
		@test all(mollweide(90, asind(1 / 2 + 1 / π)) .≈ (R, R))
	end

	@testset "Shares of built neighbours" begin
		# The middle cell of 3 × 3 built: a corner has 3 neighbours, one built; an edge cell 5; the middle 8, none built
		built = falses(3, 3)
		built[2, 2] = true
		@test neighbour_share(built; radius = 1) ≈ [1/3 1/5 1/3; 1/5 0 1/5; 1/3 1/5 1/3]
	end

	@testset "Growth allocated step by step" begin
		# A row of five cells, the first built, scored by the share of built neighbours alone: the second cell has 1 of 2;
		# once it is built, the third has 1 of 2, and every other cell none
		model = (; coefficients = [0.0, 1.0, 0.0], radius = 1, cell = 100)
		@test grow_built(BitMatrix([1 0 0 0 0]), model, 2; steps = 2) == BitMatrix([1 1 1 0 0])
	end

	@testset "A logistic regression of conversion" begin
		# At the maximum of the likelihood of a logistic regression with an intercept, the probabilities of the cells
		# not built before sum to the cells converted
		before, after = falses(9, 9), falses(9, 9)
		before[4:6, 4:6] .= true
		after .= before
		after[[3, 7, 5, 1, 9], [5, 5, 3, 1, 4]] .= true
		after[2, 8] = true
		m = growth_model(before, after; radius = 1)
		share = neighbour_share(before; radius = 1)
		p = [1 / (1 + exp(-(m.coefficients[1] + m.coefficients[2] * share[i, j] + m.coefficients[3] * hypot(i - 5, j - 5) / 10))) for i in 1:9, j in 1:9 if !before[i, j]]
		@test (m.candidates, m.converted) == (72, count(after) - 9) && sum(p) ≈ m.converted
	end

	@testset "Figure of merit" begin
		# Two cells changed in the observed map and two in the simulated, one of them the same: a hit, a miss and a false alarm
		before = [true false; false false]
		f = figure_of_merit(before, [true true; true false], [true true; false true])
		@test (f.hits, f.misses, f.false_alarms, f.figure_of_merit, f.producers, f.users) == (1, 1, 1, 1 / 3, 1 / 2, 1 / 2)
	end

	@testset "Entropy of land-use mix and the Spacematrix" begin
		# Four equal uses give 1, one use 0, two equal uses of four ln 2 / ln 4 = 1/2; a footprint of 500 and floors of
		# 1,500 on a plan of 1,000 give FSI 1.5, GSI 0.5, L 3 and OSR 0.5 / 1.5
		@test (land_use_mix([1, 1, 1, 1]), land_use_mix([5, 0, 0, 0]), land_use_mix([1, 1, 0, 0])) == (1.0, 0.0, 0.5) && !signbit(land_use_mix([5, 0, 0, 0]))
		@test spacematrix(500, 1500, 1000) == (fsi = 1.5, gsi = 0.5, l = 3.0, osr = 1 / 3)
	end

	@testset "Tickets split among crews" begin
		# Two pairs of points 1° apart on the equator: the first centre is the first of the two points farthest from the
		# mean point, the second the point farthest from it, and each pair goes to its nearer centre
		@test crew_split([0, 0.01, 1, 1.01], [0, 0, 0, 0], 2) == [1, 1, 2, 2]
	end

	@testset "A participatory budget allocated by votes" begin
		# From 9: by votes, project 1 (5) leaves 4, project 2 (4) leaves 0; the most votes within 9 are those of projects
		# 1, 3 and 4, 10 + 6 + 4 = 20 for 5 + 3 + 1, against 18 for 1 and 2; between equal votes the cheaper goes first
		@test budget_allocation([10, 8, 6, 4], [5, 4, 3, 1], 9) == [1, 2]
		@test budget_allocation([10, 8, 6, 4], [5, 4, 3, 1], 9; rule = :utilitarian) == [1, 3, 4]
		@test budget_allocation([5, 5], [3, 2], 3) == [2]
	end

	@testset "Concentration index" begin
		# Outcomes 1, 2, 3 by rising income, ranks 1/6, 1/2, 5/6: covariance 2/9, mean 2, so 2 × 2/9 / 2 = 2/9; weights
		# 3 and 1 give ranks 3/8 and 7/8, mean 3/2, covariance 3/16, so 2 × 3/16 / (3/2) = 1/4
		@test concentration_index([1, 2, 3], [10, 20, 30]) ≈ 2 / 9 && concentration_index([3, 2, 1], [10, 20, 30]) ≈ -2 / 9
		@test concentration_index([1, 3], [1, 2]; weights = [3, 1]) ≈ 1 / 4
	end
	@testset "Crop sequences: transitions and rotation measures" begin
		# Two points over three years, [1 1 2] and [2 0 1]: the first gives 1 → 1 and 1 → 2, the second no pair with a crop
		# in both years
		@test crop_transitions([1 1 2; 2 0 1]) == (codes = [1, 2], counts = [1 1; 0 0])
		# 1 1 0 1 2 2 2: six years with a crop, groups 1 and 2; the pairs with a crop in both years are 1 1 (a repeat),
		# 1 2 (a change), 2 2 and 2 2 (repeats); the longest run is 2 2 2
		@test rotation_measures([1, 1, 0, 1, 2, 2, 2]) == (declared = 6, crops = 2, changes = 1, repeats = 3, longest = 3)
		@test rotation_measures([1, 3, 2, 4, 25, 4, 3, 24, 4, 8]) == (declared = 10, crops = 7, changes = 9, repeats = 0, longest = 1)
	end

	@testset "Fuzzy zones" begin
		# Rows on the two centres belong wholly to them: zone 1 the lower, no sharing and no entropy
		crisp = fuzzy_zones(reshape([10.0, 0, 10, 0], :, 1), 2)
		@test crisp.zone == [2, 1, 2, 1] && crisp.centres ≈ [0.0; 10.0;;] && isapprox(crisp.fuzziness, 0; atol = 1e-12) && isapprox(crisp.entropy, 0; atol = 1e-12)
		# Three rows around 0 and three around 10, each group symmetric about its middle: the centres are the middles, 0.1
		# and 10.1, and the middle rows lie on them
		fz = fuzzy_zones(reshape([0.0, 0.1, 0.2, 10, 10.1, 10.2], :, 1), 2)
		@test fz.zone == [1, 1, 1, 2, 2, 2] && isapprox(fz.centres, [0.1; 10.1;;]; atol = 1e-6) && fz.membership[2, 1] ≈ 1 && fz.membership[5, 2] ≈ 1
	end

	@testset "Degree-days by McMaster and Wilhelm's two methods" begin
		# 20 and -4 above 0: method 1 takes the mean, 8; method 2 raises -4 to 0 first, (20 + 0) / 2 = 10. 35 and 15 above
		# 10 with an upper limit of 30: method 1 (35 + 15) / 2 - 10 = 15; method 2 (30 + 15) / 2 - 10 = 12.5
		@test degree_days(20, -4; base = 0) == 8 && degree_days(20, -4; base = 0, method = 2) == 10
		@test degree_days(35, 15; base = 10, upper = 30) == 15 && degree_days(35, 15; base = 10, upper = 30, method = 2) == 12.5
		@test degree_days([-2, 20], [-6, -4]; base = 0) == [0, 8] && degree_days(-2, -6; base = 0, method = 2) == 0
	end

	@testset "Soil texture class" begin
		# Points of the USDA texture triangle (sand, silt, clay): 90 5 5 sand, 10 85 5 silt, 40 40 20 loam, 20 20 60 clay,
		# 8 63 29 silty clay loam, the same doubled as well, 30 40 30 clay loam, 60 10 30 sandy clay loam, 70 20 10 sandy
		# loam, 5 50 45 silty clay, 50 5 45 sandy clay, 20 65 15 silt loam, 80 15 5 loamy sand
		@test texture_class.([90, 10, 40, 20, 8, 16, 30, 60, 70, 5, 50, 20, 80], [5, 85, 40, 20, 63, 126, 40, 10, 20, 50, 5, 65, 15],
			[5, 5, 20, 60, 29, 58, 30, 30, 10, 45, 45, 15, 5]) == ["sand", "silt", "loam", "clay", "silty clay loam", "silty clay loam",
			"clay loam", "sandy clay loam", "sandy loam", "silty clay", "sandy clay", "silt loam", "loamy sand"]
	end
	@testset "FAO-56 reference evapotranspiration and crop coefficients" begin
		# Example 18 of FAO-56: Uccle on 6 July (day 187), 50°48'N, 100 m, Tmax 21.5 and Tmin 12.3 °C, ea 1.409 kPa, u2
		# 2.078 m/s and Rs 22.07 MJ/m²: e°(21.5) = 2.564 kPa, Ra = 41.09 MJ/m² and ET0 = 3.9 mm
		@test isapprox(vapour_pressure(21.5), 2.564; atol = 0.001) && isapprox(extraterrestrial_radiation(50.80, 187), 41.09; atol = 0.01)
		@test isapprox(reference_et(21.5, 12.3, 1.409, 2.078, 22.07; latitude = 50.80, day = 187, elevation = 100), 3.9; atol = 0.05)
		# The same day from the pressure that equation 7 gives at 100 m, 100.1 kPa (Example 18)
		@test isapprox(reference_et(21.5, 12.3, 1.409, 2.078, 22.07; latitude = 50.80, day = 187, pressure = 100.1), 3.9; atol = 0.05)
		# Stages of 30, 40, 50 and 30 days, Kc 0.3, 1.2 and 0.35: day 50 is half the development, 0.3 + 0.9 / 2; day 135 half
		# the late stage, 1.2 - 0.85 / 2
		@test crop_coefficient.([30, 50, 100, 135, 200]) ≈ [0.3, 0.75, 1.2, 0.775, 0.35]
	end

	@testset "FAO-56 wind at 2 m" begin
		# FAO-56, Example 14: the factor from 10 m to 2 m is 0.75, so 3.2 m/s at 10 m is 2.4 m/s at 2 m
		@test isapprox(wind_2m(1.0; height = 10), 0.75; atol = 0.005) && isapprox(wind_2m(3.2; height = 10), 2.4; atol = 0.01)
	end

	@testset "FAO-56 soil water balance" begin
		# TAW 100 mm, p 0.5 (RAW 50), ET0 5 mm, Kc 1, no rain: 5 mm a day to 50 on day 10; on day 11 Ks is 1 (50 is not above
		# RAW), so 55; on day 12 Ks = (100 - 55) / 50 = 0.9, so 55 + 4.5 = 59.5
		b = soil_water_balance(zeros(12), fill(5.0, 12), ones(12); taw = 100, p = 0.5)
		@test b.depletion[[10, 11, 12]] == [50, 55, 59.5] && b.ks[12] == 0.9 && sum(b.irrigation) == 0
		# With irrigation the 50 mm are given on day 10, and day 11 starts again from 0
		w = soil_water_balance(zeros(12), fill(5.0, 12), ones(12); taw = 100, p = 0.5, irrigate = true)
		@test w.irrigation[10] == 50 && w.depletion[[10, 11]] == [0, 5]
		# 20 mm of rain on a full root zone with 5 mm of ET: 15 mm drain
		@test soil_water_balance([20.0], [5.0], [1.0]; taw = 100).percolation == [15]
	end

	@testset "Water held by a soil, by Saxton and Rawls" begin
		# Sand 0.4, clay 0.2, organic matter 2.5%: θ1500t = 0.13774, θ1500 = 0.13774 × 1.14 - 0.02 = 0.137024; θ33t =
		# 0.29376, θ33 = 0.29376 + 1.283 × 0.29376² - 0.374 × 0.29376 - 0.015 = 0.279610
		w = available_water(0.4, 0.2, 2.5)
		@test isapprox(w.wilting_point, 0.137024; atol = 1e-6) && isapprox(w.field_capacity, 0.279610; atol = 1e-6)
	end

	@testset "Standardised Precipitation Index" begin
		# Thom's estimate for 1, 2, 3, 4: A = ln 2.5 - mean(ln x) = 0.121777, shape (1 + √(1 + 4A/3)) / 4A = 4.266257, scale
		# 2.5 / 4.266257 = 0.585994
		g = gamma_parameters([1, 2, 3, 4])
		@test isapprox(g.shape, 4.266257; atol = 1e-6) && isapprox(g.scale, 0.585994; atol = 1e-6)
		# Two years without rain and two with: in every month half the totals are 0, so a total of 0 has the probability 1/2
		# and the index 0; the wetter year is higher; with 3 months, the first two months have no index
		totals = [zeros(24); ones(12); fill(2.0, 12)]
		index = precipitation_spi(totals, 1)
		@test all(==(0), index[1:24]) && all(index[25:36] .< index[37:48]) && all(isnan, precipitation_spi(totals, 3)[1:2])
	end

	@testset "Mann-Kendall test and Sen's slope" begin
		# 1, 2, 3, 4: S = 6, variance 4 × 3 × 13 / 18, Z = 5 / √8.667 = 1.698416, p = 0.089429; 1, 1, 2: S = 2, variance
		# (3 × 2 × 11 - 2 × 1 × 9) / 18 for the tie
		m = mann_kendall([1, 2, 3, 4])
		@test m.s == 6 && m.variance ≈ 52 / 6 && isapprox(m.z, 1.698416; atol = 1e-6) && isapprox(m.p, 0.089429; atol = 1e-6)
		@test mann_kendall([1, 1, 2]).variance ≈ 48 / 18
		# Slopes of the pairs of (1, 1), (2, 3), (3, 2), (4, 5): 2, 0.5, 4/3, -1, 1, 3; their median (1 + 4/3) / 2
		@test sens_slope(1:4, [1, 3, 2, 5]) ≈ 7 / 6
	end

	@testset "Low flows and the flow-duration curve" begin
		# 2023 at 10 m³/s, but 1 on 10 to 12 July: VCN3 1, VCN10 (3 + 70) / 10, the July mean (3 + 280) / 31 the QMNA;
		# 2024 has 10 days only and is left out
		days = [Date(2023, 1, 1):Day(1):Date(2023, 12, 31); Date(2024, 1, 1):Day(1):Date(2024, 1, 10)]
		flow = [d in Date(2023, 7, 10):Day(1):Date(2023, 7, 12) ? 1.0 : 10.0 for d in days]
		@test low_flows(days, flow) == (year = [2023], vcn3 = [1.0], vcn10 = [7.3], qmna = [283 / 31], month = [7])
		@test flow_duration([3, 1, 2]) == (exceedance = [0.25, 0.5, 0.75], flow = [3, 2, 1])
		# Nine years, 1 to 9: the dry one in five sits at (n + 1) / 5 = 2nd
		@test dry_quantile(collect(1.0:9), 5) == 2
	end

	@testset "Inverse of World Mollweide" begin
		# At the equator the map's edge, x = 2√2 R, is longitude 180; at x = 0 the top, y = √2 R, is the North Pole
		R = 6378137.0
		@test all(isapprox.(inverse_mollweide(2√2 * R, 0), (180, 0); atol = 1e-9)) && all(isapprox.(inverse_mollweide(0, √2 * R), (0, 90); atol = 1e-9))
	end

	@testset "Quadkeys of the Bing Maps tile system" begin
		# Bing's example: the tile at x 3, y 5 of level 3 has the quadkey 213; its longitudes run from -45 to 0 and its
		# latitudes from -40.98 to -66.51
		@test quadkey(-20, -55.8, 3) == "213" && quadkey(0, 0, 1) == "3"
	end

	@testset "Urban clusters of the Degree of Urbanisation" begin
		# Four cells of 1 km, each of 10 by 10 cells of 100 m: 3,000 and 2,500 residents side by side, 400 below the second,
		# 100 below the first. The first three, all of 300 a km² or more, make 5,900 residents together; the fourth
		# is below 300 a km²
		x, y = -18_041_000 .+ 50 .+ 100 .* (0:19), 9_000_000 .- 50 .- 100 .* (0:19)
		km = [3000 2500; 100 400]
		values = [km[(i - 1) ÷ 10 + 1, (j - 1) ÷ 10 + 1] / 100 for i in 1:20, j in 1:20]
		urban = urban_clusters((; values, x, y))
		@test [urban[1, 1] urban[1, 11]; urban[11, 1] urban[11, 11]] == [true true; false true]
		@test !any(urban_clusters((; values, x, y); residents = 6000))
	end

	@testset "Residents within a distance" begin
		# 10, 20, 30 and 40 residents at 100, 600, 2,500 m and beyond reach: 10 of the 100 within 500 m; of the first column,
		# 10 of 40
		values, metres = [10.0 20; 30 40], [100 600; 2500 Inf]
		@test share_within((; values), metres, 500) == (residents = 100, near = 10, share = 10)
		@test share_within((; values), metres, 500; keep = [true false; true false]).share == 25
	end

	@testset "Nearest point to each cell" begin
		# A cell at 0, 0: the points 0.01° north and 0.02° east lie 6,371,008.8 × π / 180 × 0.01 = 1,111.9508 m and twice
		# that away; nothing lies within 1 km
		grid = (; values = [1.0;;], x = [0.0], y = [0.0])
		near = nearest_point(grid, [0.02, 0.0], [0.0, 0.01])
		@test near.index == [2;;] && isapprox(near.metres[1], 1111.9508; atol = 1e-4)
		@test nearest_point(grid, [0.02, 0.0], [0.0, 0.01]; within = 1000) == (index = [0;;], metres = [Inf;;])
	end

	@testset "Travel time to the nearest of several nodes" begin
		# 1 → 2 in 10 s, 2 → 3 in 20 s, 3 → 1 in 5 s, and 4 alone: to 3, 30 s from 1 and 20 from 2; to 1 or 3, 20 from 2
		g = SimpleDiGraph(4)
		foreach(e -> add_edge!(g, e...), [(1, 2), (2, 3), (3, 1)])
		net = (; g, seconds = sparse([1, 2, 3], [2, 3, 1], [10.0, 20, 5], 4, 4))
		@test time_to_nearest(net, [3]) == [30, 20, 0, Inf] && time_to_nearest(net, [1, 3]) == [0, 20, 0, Inf]
	end

	@testset "Cross-tabulation of two maps" begin
		# Column by column the pairs are (1, 1), (0, 2), (2, 1) and (2, 5): the cell of 0 is left out, and 7 has no class
		@test cross_tabulation([1 2; 0 2], [1 1; 2 5]) == (classes = [1, 2, 5], counts = [1 0 0; 1 0 1; 0 0 0])
		@test recoded([1 2; 7 11], IO_COMMON) == [1 2; 5 8] && recoded([3], IO_COMMON) == [0]
	end

	@testset "Components of change of Pontius, Shusas and McEachern" begin
		# Rows total 7, 4, 6 and columns 6, 9, 2 about a diagonal of 5, 3, 2: gains 1, 6, 0 and losses 2, 1, 4
		@test change_components([5 2 0; 1 3 0; 0 4 2]) == (persistence = [5, 3, 2], gain = [1, 6, 0], loss = [2, 1, 4], net = [1, 5, 4], swap = [2, 2, 0], total = [3, 7, 4])
	end

	@testset "Quantity and allocation disagreement of Pontius and Millones" begin
		# Of 100 cells, rows 0.4, 0.6 and columns 0.5, 0.5 about a diagonal of 0.3, 0.4: quantity |0.4 - 0.5| + |0.6 - 0.5|
		# halved, 0.1; allocation 2 min(0.1, 0.2) + 2 min(0.2, 0.1) halved, 0.2
		m = map_agreement([30 10; 20 40])
		@test all(isapprox.((m.agreement, m.quantity, m.allocation, m.class_quantity..., m.class_allocation...), (0.7, 0.1, 0.2, 0.1, 0.1, 0.2, 0.2)))
	end

	@testset "Patches by eight neighbours and the landscape metrics" begin
		# Three patches: two cells along the top, one alone at the bottom left, and two that touch by a corner; on cells of
		# 100 m (1 ha) of a square of 12 ha, 6 edges between rows and 5 between columns, 11 × 100 m / 12 ha, and the mesh
		# (2² + 1² + 2²) / 12
		mask = Bool[1 1 0 0; 0 0 0 1; 1 0 1 0]
		@test patches(mask) == [1 1 0 0; 0 0 0 3; 2 0 3 0]
		m = landscape_metrics(mask; cell = 100)
		@test (m.area, m.patches) == (5, 3) && all(isapprox.((m.mean_area, m.largest, m.edge_density, m.mesh), (5 / 3, 100 * 2 / 12, 1100 / 12, 0.75)))
		@test landscape_metrics(falses(2, 2); cell = 30) == (area = 0, patches = 0, mean_area = 0.0, largest = 0, edge_density = 0, mesh = 0.0)
	end

	@testset "Weibull fits by maximum likelihood and by moments" begin
		# Speeds 1 and e: the likelihood equation 1/k = (e^k)/(1 + e^k) - 1/2 is k tanh(k/2) = 2, whose root is twice that of
		# x tanh x = 1, and c = ((1 + e^k)/2)^(1/k); speeds 2, 4 and 6 have a mean of 4 and a standard deviation of 2, so
		# k = (2/4)^-1.086 and c = 4/Γ(1 + 1/k); a calm (0) is left out
		ml = weibull_fit([1, exp(1), 0])
		@test isapprox(ml.k, 2.399357280515468; rtol = 1e-9) && isapprox(ml.c, 2.111344648570565; rtol = 1e-9)
		mm = weibull_fit([2, 4, 6]; method = :moments)
		@test isapprox(mm.k, 2^1.086; rtol = 1e-12) && isapprox(mm.c, 4.516501628144302; rtol = 1e-9)
		@test_throws ArgumentError weibull_fit([0, 3])
	end

	@testset "Wind power density from speeds and from a Weibull distribution" begin
		# Half of 1.225 times the mean of 2³ and 4³, 36; and for k = 2, c = 1, half of 1.225 times Γ(2.5) = 3√π/4
		@test wind_power_density([2, 4]) ≈ 22.05
		@test wind_power_density(2, 1) ≈ 0.6125 * 3 * sqrt(pi) / 4
	end

	@testset "A turbine's output from its power curve" begin
		# A curve of 0, 100, 300 and 500 kW at 3 to 6 m/s, cut in at 3.5 and out at 5.5 m/s
		curve = (; speed = [3.0, 4, 5, 6], power = [0.0, 100, 300, 500], cut_in = 3.5, cut_out = 5.5)
		@test turbine_output([2, 3.5, 4.5, 5.5, 5.6, 7], curve) == [0, 50, 200, 400, 0, 0]
	end

	@testset "Hours by sector of wind direction" begin
		# Four sectors of 90 degrees centred on 0, 90, 180 and 270: 10 and 350 fall in the first, 100 in the second, 190 in
		# the third
		s = wind_sectors([1, 2, 3, 4], [10, 350, 100, 190]; sectors = 4)
		@test (s.centre, s.share, s.mean_speed[1:3], isnan(s.mean_speed[4])) == ([0, 90, 180, 270], [50, 25, 25, 0], [1.5, 3, 4], true)
	end

	@testset "Exact Euclidean distance to the nearest marked cell" begin
		# From the corner (1, 1) of a grid of 3 by 4 the far corner is √(2² + 3²) away; with a second mark at (3, 4), the
		# cell (2, 2) is √2 from the first and √5 from the second; cells of 2 double the distances
		one = falses(3, 4); one[1, 1] = true
		@test distance_to(one; cell = 2) ≈ 2 .* [sqrt((i - 1)^2 + (j - 1)^2) for i in 1:3, j in 1:4]
		two = copy(one); two[3, 4] = true
		@test distance_to(two)[2, 2] ≈ sqrt(2) && distance_to(two)[3, 3] == 1
		@test all(isinf, distance_to(falses(2, 2)))
	end
	@testset "L-moments, Gumbel and GEV fits by L-moments" begin
		# For 1, 2, 3, 4, 10: b0 = 4, b1 = 15/5 = 3, b2 = 12.5/5 = 2.5, so l1 = 4, l2 = 2, l3 = 1 and t3 = 0.5; the Gumbel
		# scale is 2/ln 2 and its location 4 less Euler's constant times it; the GEV from z = 2/3.5 − ln 2/ln 3 (Hosking,
		# Wallis and Wood), its values computed apart with Python's math.gamma
		x = [3, 10, 1, 4, 2]
		@test all(values(lmoments(x)) .≈ (4, 2, 1, 0.5))
		gu = gumbel_fit(x)
		@test gu.scale ≈ 2.8853900817779268 && gu.location ≈ 2.3345076454462657
		gv = gev_fit(x)
		@test gv.location ≈ 1.9135904757934803 && gv.scale ≈ 1.4985212485983537 && gv.shape ≈ -0.45715651985590605
		@test return_level(gu, 100) ≈ 15.607732599085805 && return_level(gv, 100) ≈ 25.483810705026215
		@test return_period(gu, 10) ≈ 14.754427400141706 && return_period(gv, 10) ≈ 15.679348128709993
		@test return_period(gv, return_level(gv, 50)) ≈ 50
		# Gringorten: ranks 3, 1, 2 of 3 are not exceeded with (r − 0.44)/3.12
		@test empirical_return_period([3, 1, 2]) ≈ [1 / (1 - 2.56 / 3.12), 1 / (1 - 0.56 / 3.12), 2]
	end

	@testset "Annual maxima and minima" begin
		# 2020 complete with its highest value on 10 March, 2021 with values on half its days only; water years from
		# October name 2019 the days up to September 2020
		days = collect(Date(2020, 1, 1):Day(1):Date(2021, 12, 31))
		values = [d == Date(2020, 3, 10) ? 50.0 : d == Date(2020, 3, 11) ? -5.0 : year(d) == 2021 && isodd(dayofyear(d)) ? NaN : 1.0 for d in days]
		a = annual_maxima(days, values)
		@test (a.years, a.values, a.days) == ([2020], [50.0], [Date(2020, 3, 10)])
		@test annual_maxima(days, values; least = 0.4).years == [2020, 2021]
		@test annual_maxima(days, values; lowest = true).values == [-5.0]
		@test annual_maxima(days, values; first_month = 10, least = 0).years == [2019, 2020, 2021]
	end

	@testset "Magnitude of completeness and b-value" begin
		# The bin of 1.2 holds the most events, plus 0.2; for 2.0, 2.1, 2.3, 2.0, 2.6 of 2.0 or more, the mean 2.2 gives
		# b = log10(e)/(2.2 − 1.95) and Shi and Bolt's deviation 2.30b²√(0.26/20)
		@test completeness_magnitude([1.0, 1.1, 1.1, 1.2, 1.2, 1.2, 1.3, 1.5]) ≈ 1.4
		b = b_value([2.0, 2.1, 2.3, 2.0, 2.6, 1.9]; completeness = 2.0)
		@test b.n == 5 && b.b ≈ 1.7371779276130057 && b.sd ≈ 0.7913855522935017 && b.a ≈ 4.173325859562031
	end

	@testset "Modified Omori law by maximum likelihood" begin
		# 300 times drawn at the quantiles of K/(t + 0.1)^1.2 on (0, 10]; the fit matches the best point of a fine grid
		# of the log-likelihood written out here
		c0, p0, T = 0.1, 1.2, 10.0
		A(c, p, a, b) = ((b + c)^(1 - p) - (a + c)^(1 - p)) / (1 - p)
		t = [((c0^(1 - p0) + (1 - p0) * A(c0, p0, 0, T) * (i - 0.5) / 300))^(1 / (1 - p0)) - c0 for i in 1:300]
		loglik(c, p) = 300 * log(300 / A(c, p, 0, T)) - 300 - p * sum(log.(t .+ c))
		grid = [(c, p) for c in exp.(range(log(0.01), log(1); length = 401)), p in range(0.8, 1.6; length = 400)]  # p = 1 left out of the formula
		best = grid[argmax([loglik(g...) for g in grid])]
		o = omori_fit(t; stop = T)
		@test abs(log(o.c) - log(best[1])) < 0.02 && abs(o.p - best[2]) < 0.003 && o.K ≈ 300 / A(o.c, o.p, 0, T)
	end

	@testset "Calendar percentiles, spells and indices of extreme temperature" begin
		# The values of 2000 are their day of the year: the 90th percentile of the window of 9 April is 98 + 0.9 × 4; the
		# window of 1 January reaches back to 30 and 31 December
		days = collect(Date(2000, 1, 1):Day(1):Date(2000, 12, 31))
		thresholds = calendar_percentile(days, Float64.(dayofyear.(days)); base = (2000, 2000))
		@test thresholds[100] ≈ 101.6 && thresholds[1] ≈ 365.6
		# Six days above the thresholds, a day below, then three; a missing day breaks a spell, so that four days and five
		# make none
		ten = collect(Date(2001, 5, 1):Day(1):Date(2001, 5, 10))
		s = spells(ten, [1, 1, 1, 3, 1, 1, 0, 1, 1, 1], zeros(366))
		@test (s.starts, s.lengths, s.extremes) == ([Date(2001, 5, 1)], [6], [3.0])
		@test isempty(spells(ten[[1:4; 6:10]], ones(9), zeros(366)).starts)
		# Two years of 30 °C days and 21 °C nights, with three nights of −1 °C at the start of 2001
		two = collect(Date(2000, 1, 1):Day(1):Date(2001, 12, 31))
		tn = [d < Date(2001, 1, 4) && year(d) == 2001 ? -1.0 : 21.0 for d in two]
		c = climate_indices(two, fill(30.0, length(two)), tn; base = (2000, 2001))
		@test c == (; years = [2000, 2001], summer_days = [366, 365], tropical_nights = [366, 362], frost_days = [0, 3], ice_days = [0, 0],
			txx = [30.0, 30.0], tnn = [21.0, -1.0], warm_spell_days = [0, 0], cold_spell_days = [0, 0])
	end

	@testset "Saffir-Simpson categories" begin
		@test saffir_simpson.([33, 34, 63, 64, 83, 96, 112, 113, 136, 137]) == [-1, 0, 0, 1, 2, 3, 3, 4, 4, 5]
		@test ismissing(saffir_simpson(missing))
	end

	@testset "Rain events, thresholds and frequency ratios" begin
		# The event ends on the last day (6 mm) and goes back to 3 mm after two dry days: 4 days, 3 + 4 + 0 + 6 mm; none when
		# the last two days are dry; truncated when the series starts within it
		@test rain_event([0, 5, 5, 0, 0, 3, 4, 0, 6]) == (; duration = 4, total = 13.0, truncated = false)
		@test rain_event([5, 5, 0, 0]).duration == 0
		@test rain_event([2, 2, 0, 3]) == (; duration = 4, total = 7.0, truncated = true)
		# log10 E = 1.1, 1.4, 2.1, 2.4 at log10 D = 0 to 3: the least-squares line 1.06 + 0.46x, whose residuals 0.04, −0.12,
		# 0.12, −0.04 have the 5% quantile −0.12 + 0.15 × 0.08
		t = power_threshold([1, 10, 100, 1000, 0], 10 .^ [1.1, 1.4, 2.1, 2.4, 1.0])
		@test t.n == 4 && t.gamma ≈ 0.46 && t.alpha ≈ 10^1.06 && t.threshold_alpha ≈ 10^(1.06 - 0.108)
		# Two of three events in class 1, which has one cell of five
		f = frequency_ratio([1, 1, 2], [1, 2, 2, 2, 3], [1, 2, 3, 4])
		@test f[1:3] ≈ [10 / 3, 5 / 9, 0] && isnan(f[4])
	end
end
