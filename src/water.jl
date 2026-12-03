# Water resources and irrigation: the groundwater levels, river flows and water withdrawals of France from Hub'Eau, the
# reference evapotranspiration and soil water balance of FAO-56, the water a soil holds by Saxton and Rawls, the
# Standardised Precipitation Index, the Mann-Kendall test with Sen's slope, and the low flows of a river

const HUBEAU_API = "https://hubeau.eaufrance.fr/api"

# The pages of a Hub'Eau request, each followed by the link `next` of the one before, kept in `folder` as stem_1.json,
# stem_2.json and so on, and read from there later
function hubeau_pages(con, url, stem; folder)
	files = String[]
	while url !== nothing
		file = cached(url, joinpath(mkpath(folder), "$(stem)_$(length(files) + 1).json"))
		push!(files, file)
		next = scalar(con, "SELECT CAST(content AS JSON)->>'next' FROM read_text('$(quoted(file))')")
		url = ismissing(next) || isempty(next) ? nothing : next
	end
	return files
end

# The stem of a file of today, the files of the same stem of other days removed from the folder
function today_stem(folder, stem)
	mkpath(folder)
	foreach(f -> startswith(f, stem * "_") && !startswith(f, "$(stem)_$(today())") && rm(joinpath(folder, f)), readdir(folder))
	return "$(stem)_$(today())"
end

# The windows of ten years from the year `first` to today, the last one, still growing, named by today's date
function decades(first::Integer)
	return [(Date(y), min(Date(y + 9, 12, 31), today()), y + 9 >= year(today())) for y in first:10:year(today())]
end

filename_safe(code) = replace(code, r"[^A-Za-z0-9_-]" => "-")

"""
    groundwater_wells(con, box; folder, table = "wells")

The wells and boreholes of France's network of groundwater levels (ADES) in the box `(west, south, east, north)`, in
degrees, from Hub'Eau's API of groundwater levels, without an account; the answer is kept in `folder`, for the day.
The table `table` has a row for each well: `code` (its code in the national register of the subsoil, BSS), `name`,
`commune`, `lon`, `lat`, `ground` (the altitude of the ground, m), `depth` (the depth of the well, m), `aquifer` (its
body of groundwater), `first` and `last` (the dates of its first and last measurement) and `measurements`. Returns
the number of wells.
"""
function groundwater_wells(con, box; folder::AbstractString, table::AbstractString = "wells")
	tag = join(round.(box; digits = 4), "_")
	files = hubeau_pages(con, "$(HUBEAU_API)/v1/niveaux_nappes/stations?bbox=$(join(box, ","))&size=5000&format=json", today_stem(folder, "wells_$(tag)"); folder)
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	SELECT x->>'code_bss' AS code, coalesce(x->>'libelle_pe', x->>'code_bss') AS name, x->>'nom_commune' AS commune,
		CAST(x->>'x' AS DOUBLE) AS lon, CAST(x->>'y' AS DOUBLE) AS lat, TRY_CAST(x->>'altitude_station' AS DOUBLE) AS ground,
		TRY_CAST(x->>'profondeur_investigation' AS DOUBLE) AS depth, x->>'/noms_masse_eau_edl/0' AS aquifer,
		TRY_CAST(x->>'date_debut_mesure' AS DATE) AS first, TRY_CAST(x->>'date_fin_mesure' AS DATE) AS last,
		CAST(x->>'nb_mesures_piezo' AS INTEGER) AS measurements
	FROM $(jsonrows(files, "/data")) ORDER BY measurements DESC""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    groundwater_levels(con, code; folder, table = "levels")

The groundwater levels of the well `code` (its BSS code, as [`groundwater_wells`](@ref) gives it) from Hub'Eau's API of
groundwater levels, without an account, read ten years at a time and kept in `folder`; the last ten years are read
again on a later day. The table `table` has a row for each day measured: `day`, `level` (the altitude of the water,
m above the French levelling datum, NGF) and `depth` (its depth below the measuring mark, m), the mean of the day's
measurements. Returns the number of days.
"""
function groundwater_levels(con, code::AbstractString; folder::AbstractString, table::AbstractString = "levels")
	station = hubeau_pages(con, "$(HUBEAU_API)/v1/niveaux_nappes/stations?code_bss=$(encoded(code))&format=json", today_stem(folder, "well_$(filename_safe(code))"); folder)
	start = scalar(con, "SELECT min(TRY_CAST(x->>'date_debut_mesure' AS DATE)) FROM $(jsonrows(station, "/data"))")
	ismissing(start) && throw(ArgumentError("Hub'Eau has no well $(code)"))
	files = String[]
	for (from, to, growing) in decades(year(start))
		stem = "levels_$(filename_safe(code))_$(year(from))"
		append!(files, hubeau_pages(con, "$(HUBEAU_API)/v1/niveaux_nappes/chroniques?code_bss=$(encoded(code))&date_debut_mesure=$(from)&date_fin_mesure=$(to)&size=20000&sort=asc&format=json",
			growing ? today_stem(folder, stem) : stem; folder))
	end
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	SELECT CAST(x->>'date_mesure' AS DATE) AS day, avg(TRY_CAST(x->>'niveau_nappe_eau' AS DOUBLE)) AS level, avg(TRY_CAST(x->>'profondeur_nappe' AS DOUBLE)) AS depth
	FROM $(jsonrows(files, "/data")) GROUP BY day ORDER BY day""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    river_gauges(con, box; folder, table = "gauges")

The gauging stations of France's rivers in the box `(west, south, east, north)`, in degrees, from Hub'Eau's API of
hydrometry, without an account; the answer is kept in `folder`, for the day. The table `table` has a row for each
station: `code`, `name`, `river`, `lon`, `lat`, `opened` (the date it opened) and `in_service`. Returns the number of
stations.
"""
function river_gauges(con, box; folder::AbstractString, table::AbstractString = "gauges")
	tag = join(round.(box; digits = 4), "_")
	files = hubeau_pages(con, "$(HUBEAU_API)/v2/hydrometrie/referentiel/stations?bbox=$(join(box, ","))&size=5000&format=json", today_stem(folder, "gauges_$(tag)"); folder)
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	SELECT x->>'code_station' AS code, x->>'libelle_station' AS name, x->>'libelle_cours_eau' AS river,
		CAST(x->>'longitude_station' AS DOUBLE) AS lon, CAST(x->>'latitude_station' AS DOUBLE) AS lat,
		TRY_CAST(left(x->>'date_ouverture_station', 10) AS DATE) AS opened, CAST(x->>'en_service' AS BOOLEAN) AS in_service
	FROM $(jsonrows(files, "/data")) ORDER BY opened""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    river_flows(con, code; folder, table = "flows")

The daily mean flows of the gauging station `code` (as [`river_gauges`](@ref) gives it) from Hub'Eau's API of
hydrometry (the series QmnJ), without an account, read ten years at a time and kept in `folder`; the last ten years
are read again on a later day. The table `table` has a row for each day: `day`, `flow` (m³/s) and `status` (whether
the value is validated). Returns the number of days.
"""
function river_flows(con, code::AbstractString; folder::AbstractString, table::AbstractString = "flows")
	station = hubeau_pages(con, "$(HUBEAU_API)/v2/hydrometrie/referentiel/stations?code_station=$(encoded(code))&format=json", today_stem(folder, "gauge_$(filename_safe(code))"); folder)
	start = scalar(con, "SELECT min(TRY_CAST(left(x->>'date_ouverture_station', 10) AS DATE)) FROM $(jsonrows(station, "/data"))")
	ismissing(start) && throw(ArgumentError("Hub'Eau has no gauging station $(code)"))
	files = String[]
	for (from, to, growing) in decades(year(start))
		stem = "flows_$(filename_safe(code))_$(year(from))"
		append!(files, hubeau_pages(con, "$(HUBEAU_API)/v2/hydrometrie/obs_elab?code_entite=$(encoded(code))&grandeur_hydro_elab=QmnJ&date_debut_obs_elab=$(from)&date_fin_obs_elab=$(to)&size=20000&format=json",
			growing ? today_stem(folder, stem) : stem; folder))
	end
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	SELECT CAST(x->>'date_obs_elab' AS DATE) AS day, any_value(CAST(x->>'resultat_obs_elab' AS DOUBLE) / 1000) AS flow, any_value(x->>'libelle_statut') AS status
	FROM $(jsonrows(files, "/data")) GROUP BY day ORDER BY day""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    water_withdrawals(con, box; folder, table = "withdrawals")

The yearly volumes drawn by the water works of France in the box `(west, south, east, north)`, in degrees, from the
national register of water withdrawals (BNPE), through Hub'Eau's API of withdrawals, without an account; the answers
are kept in `folder`, for the day. The table `table` has a row for each work and year: `work` (its code), `name`,
`commune`, `lon`, `lat`, `year`, `volume` (m³), `use` (irrigation, drinking water, industry and so on), `source`
(groundwater or surface water) and `status` (whether the volume was drawn). Returns the number of rows.
"""
function water_withdrawals(con, box; folder::AbstractString, table::AbstractString = "withdrawals")
	tag = join(round.(box; digits = 4), "_")
	volumes = hubeau_pages(con, "$(HUBEAU_API)/v1/prelevements/chroniques?bbox=$(join(box, ","))&size=20000&format=json", today_stem(folder, "withdrawals_$(tag)"); folder)
	works = hubeau_pages(con, "$(HUBEAU_API)/v1/prelevements/referentiel/ouvrages?bbox=$(join(box, ","))&size=20000&format=json", today_stem(folder, "works_$(tag)"); folder)
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	WITH w AS (SELECT x->>'code_ouvrage' AS work, any_value(x->>'code_type_milieu') AS code, any_value(x->>'libelle_type_milieu') AS source FROM $(jsonrows(works, "/data")) GROUP BY work)
	SELECT v.x->>'code_ouvrage' AS work, v.x->>'nom_ouvrage' AS name, v.x->>'nom_commune' AS commune,
		CAST(v.x->>'longitude' AS DOUBLE) AS lon, CAST(v.x->>'latitude' AS DOUBLE) AS lat, CAST(v.x->>'annee' AS INTEGER) AS year,
		CAST(v.x->>'volume' AS DOUBLE) AS volume,
		CASE v.x->>'code_usage' WHEN 'IRR' THEN 'irrigation' WHEN 'AEP' THEN 'drinking water' WHEN 'IND' THEN 'industry' WHEN 'ENE' THEN 'energy'
			WHEN 'CAN' THEN 'canals' ELSE lower(v.x->>'libelle_usage') END AS use,
		CASE w.code WHEN 'SOUT' THEN 'groundwater' WHEN 'CONT' THEN 'surface water' WHEN 'LIT' THEN 'coastal water' ELSE coalesce(lower(w.source), 'unknown') END AS source,
		v.x->>'libelle_statut_instruction' AS status
	FROM $(jsonrows(volumes, "/data")) v LEFT JOIN w ON w.work = v.x->>'code_ouvrage'
	ORDER BY year, work""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    vapour_pressure(t)

The saturation vapour pressure at the temperature `t` (°C), in kPa, by equation 11 of FAO-56 (Allen et al. 1998); at
the dew point, the actual vapour pressure (equation 14).
"""
vapour_pressure(t::Real) = 0.6108 * exp(17.27t / (t + 237.3))

"""
    extraterrestrial_radiation(latitude, day)

The extraterrestrial radiation of the day of the year `day` at `latitude` (degrees, south negative), in MJ m⁻² day⁻¹,
by equations 21 to 25 of FAO-56 (Allen et al. 1998).
"""
function extraterrestrial_radiation(latitude::Real, day::Integer)
	φ = deg2rad(latitude)
	dr = 1 + 0.033cos(2π * day / 365)
	δ = 0.409sin(2π * day / 365 - 1.39)
	ωs = acos(clamp(-tan(φ) * tan(δ), -1, 1))
	return 24 * 60 / π * 0.0820 * dr * (ωs * sin(φ) * sin(δ) + cos(φ) * cos(δ) * sin(ωs))
end

"""
    wind_2m(speed; height = 10)

The wind speed at 2 m above the ground from the speed `speed` measured at `height` m, by the logarithmic wind profile
of FAO-56 (equation 47), for a short grass surface.
"""
wind_2m(speed::Real; height::Real = 10) = speed * 4.87 / log(67.8 * height - 5.42)

"""
    reference_et(tmax, tmin, ea, wind, radiation; latitude, day, elevation = nothing, pressure = nothing)

The reference evapotranspiration of a day, in mm, by the FAO Penman-Monteith equation (equation 6 of FAO-56, Allen et
al. 1998), from the highest and lowest temperature `tmax` and `tmin` (°C), the actual vapour pressure `ea` (kPa, the
saturation vapour pressure at the dew point, [`vapour_pressure`](@ref)), the wind speed at 2 m `wind` (m/s) and the
solar radiation `radiation` (MJ m⁻² day⁻¹), on the day of the year `day` at `latitude` (degrees), at the `elevation`
(m) or the surface `pressure` (kPa), one given and the other from it by equation 7; the net radiation by equations 37
to 40 with the albedo 0.23, and no soil heat flux, as FAO-56 takes it for a day.
"""
function reference_et(tmax::Real, tmin::Real, ea::Real, wind::Real, radiation::Real; latitude::Real, day::Integer, elevation = nothing, pressure = nothing)
	(elevation === nothing) != (pressure === nothing) || throw(ArgumentError("give the elevation or the pressure"))
	pressure === nothing && (pressure = 101.3 * ((293 - 0.0065elevation) / 293)^5.26)
	elevation === nothing && (elevation = 293 * (1 - (pressure / 101.3)^(1 / 5.26)) / 0.0065)
	t = (tmax + tmin) / 2
	Δ = 4098 * vapour_pressure(t) / (t + 237.3)^2
	γ = 0.665e-3 * pressure
	es = (vapour_pressure(tmax) + vapour_pressure(tmin)) / 2
	ra = extraterrestrial_radiation(latitude, day)
	rso = (0.75 + 2e-5elevation) * ra
	rns = (1 - 0.23) * radiation
	rnl = 4.903e-9 * ((tmax + 273.16)^4 + (tmin + 273.16)^4) / 2 * (0.34 - 0.14sqrt(max(ea, 0))) * (1.35min(radiation / rso, 1.0) - 0.35)
	rn = rns - rnl
	return (0.408Δ * rn + γ * 900 / (t + 273) * wind * (es - ea)) / (Δ + γ * (1 + 0.34wind))
end

"""
    crop_coefficient(day; kc = (0.3, 1.2, 0.35), stages = (30, 40, 50, 30))

The crop coefficient of the day `day` after sowing (day 1 the first), by the single crop coefficient of FAO-56 (Allen et
al. 1998): `kc` gives the coefficients of the initial stage, the mid-season stage and the end of the late stage, and
`stages` the lengths in days of the initial, development, mid-season and late stages; the coefficient is constant in
the initial and mid-season stages and linear between them in the development and late stages (equation 66). The
defaults are those of FAO-56 for grain maize sown in April in Spain or California. Beyond the season, the coefficient at its end.
"""
function crop_coefficient(day::Integer; kc = (0.3, 1.2, 0.35), stages = (30, 40, 50, 30))
	ini, mid, fin = kc
	l1, l2, l3, l4 = stages
	day <= l1 && return float(ini)
	day <= l1 + l2 && return ini + (day - l1) / l2 * (mid - ini)
	day <= l1 + l2 + l3 && return float(mid)
	day <= l1 + l2 + l3 + l4 && return mid + (day - l1 - l2 - l3) / l4 * (fin - mid)
	return float(fin)
end

"""
    soil_water_balance(rain, et0, kc; taw, p = 0.55, irrigate = false, depletion = 0)

The daily water balance of the root zone by chapter 8 of FAO-56 (Allen et al. 1998), from the rain `rain` and the
reference evapotranspiration `et0` (mm, a value for each day) and the crop coefficient `kc` of each day: the total
available water `taw` (mm) and the fraction `p` of it the crop takes up without stress give the readily available water
p × taw; the depletion of the root zone falls with rain and rises with the crop's evapotranspiration, which the water
stress coefficient Ks (equation 84) lowers once the depletion at the start of the day exceeds the readily available
water; water beyond field capacity drains below the roots (equation 88). Runoff and capillary rise are left out. With
`irrigate`, the root zone is refilled to field capacity on each day its depletion reaches the readily available water.
`depletion` is the depletion on the first morning. Returns `(; depletion, ks, eta, percolation, irrigation)`, each a
value for each day: the depletion at the end of the day, Ks, the actual evapotranspiration, the water drained and the
water given.
"""
function soil_water_balance(rain::AbstractVector{<:Real}, et0::AbstractVector{<:Real}, kc::AbstractVector{<:Real}; taw::Real, p::Real = 0.55, irrigate::Bool = false, depletion::Real = 0)
	n = length(rain)
	length(et0) == n == length(kc) || throw(ArgumentError("rain, et0 and kc have a value for each day"))
	taw > 0 && 0 < p < 1 || throw(ArgumentError("taw is above 0 and p between 0 and 1"))
	raw = p * taw
	out = (depletion = zeros(n), ks = zeros(n), eta = zeros(n), percolation = zeros(n), irrigation = zeros(n))
	d = float(depletion)
	for i in 1:n
		ks = d > raw ? max((taw - d) / ((1 - p) * taw), 0.0) : 1.0
		eta = ks * kc[i] * et0[i]
		d = d - rain[i] + eta
		if d < 0
			out.percolation[i] = -d
			d = 0.0
		end
		d = min(d, taw)
		if irrigate && d >= raw
			out.irrigation[i] = d
			d = 0.0
		end
		out.depletion[i], out.ks[i], out.eta[i] = d, ks, eta
	end
	return out
end

"""
    available_water(sand, clay, organic_matter)

The water content of a soil at field capacity (33 kPa) and at the permanent wilting point (1500 kPa), as volume
fractions, by the equations of Saxton and Rawls (2006) from its sand and clay (fractions of the mineral soil, 0 to 1)
and organic matter (% by weight). Returns `(; field_capacity, wilting_point)`; their difference times the depth of
the roots is the total available water of FAO-56.
"""
function available_water(sand::Real, clay::Real, organic_matter::Real)
	s, c, om = sand, clay, organic_matter
	wp = -0.024s + 0.487c + 0.006om + 0.005s * om - 0.013c * om + 0.068s * c + 0.031
	fc = -0.251s + 0.195c + 0.011om + 0.006s * om - 0.027c * om + 0.452s * c + 0.299
	return (field_capacity = fc + 1.283fc^2 - 0.374fc - 0.015, wilting_point = wp + 0.14wp - 0.02)
end

"""
    gamma_parameters(x)

The shape and scale of a gamma distribution fitted to the positive values `x` by Thom's approximation of the maximum
likelihood estimators (Thom 1958), for the Standardised Precipitation Index. Returns `(; shape, scale)`.
"""
function gamma_parameters(x::AbstractVector{<:Real})
	all(>(0), x) || throw(ArgumentError("the values are above 0"))
	m = mean(x)
	a = log(m) - mean(log.(x))
	shape = (1 + sqrt(1 + 4a / 3)) / (4a)
	return (; shape, scale = m / shape)
end

"""
    precipitation_spi(totals, scale; first_month = 1, years = nothing)

The Standardised Precipitation Index (McKee, Doesken and Kleist 1993) of the monthly rain `totals`, in calendar order
from the month `first_month` of the first year: the totals summed over `scale` months, a gamma distribution fitted by
[`gamma_parameters`](@ref) to the sums ending in each calendar month, with the share of sums of zero apart, and each
sum turned into the value of a standard normal of the same probability (Svoboda, Hayes and Wood 2012). `years`, a
range of the indices of the years (1 the first), fits the distributions on those years only, such as a period of
reference. The first `scale - 1` months have no index (NaN).
"""
function precipitation_spi(totals::AbstractVector{<:Real}, scale::Integer; first_month::Integer = 1, years = nothing)
	n = length(totals)
	sums = [k < scale ? NaN : sum(@view totals[k-scale+1:k]) for k in 1:n]
	month_of(k) = mod1(first_month + k - 1, 12)
	year_of(k) = (first_month + k - 2) ÷ 12 + 1
	index = fill(NaN, n)
	for m in 1:12
		ks = [k for k in 1:n if month_of(k) == m && !isnan(sums[k])]
		fit = [k for k in ks if years === nothing || year_of(k) in years]
		length(fit) >= 3 || continue
		positive = [sums[k] for k in fit if sums[k] > 0]
		q = 1 - length(positive) / length(fit)
		g = gamma_parameters(positive)
		for k in ks
			h = q + (1 - q) * (sums[k] > 0 ? gamma_inc(g.shape, sums[k] / g.scale)[1] : 0.0)
			index[k] = sqrt(2) * erfinv(2clamp(h, 1e-12, 1 - 1e-12) - 1)
		end
	end
	return index
end

"""
    mann_kendall(y)

The Mann-Kendall test of a trend in the series `y` (Mann 1945; Kendall 1975): S, the sum of the signs of every later
value less every earlier one, its variance with the correction for ties, the normal score Z with the continuity
correction, and the two-sided p-value. Returns `(; s, variance, z, p)`.
"""
function mann_kendall(y::AbstractVector{<:Real})
	n = length(y)
	s = sum(sign(y[j] - y[i]) for i in 1:n-1 for j in i+1:n; init = 0)
	ties = [count(==(v), y) for v in unique(y)]
	variance = (n * (n - 1) * (2n + 5) - sum(t * (t - 1) * (2t + 5) for t in ties)) / 18
	z = s > 0 ? (s - 1) / sqrt(variance) : s < 0 ? (s + 1) / sqrt(variance) : 0.0
	return (; s, variance, z, p = erfc(abs(z) / sqrt(2)))
end

"""
    sens_slope(t, y)

Sen's estimator of the slope of `y` against `t` (Sen 1968): the median of the slopes of every pair of points with
different `t`.
"""
function sens_slope(t::AbstractVector{<:Real}, y::AbstractVector{<:Real})
	slopes = [(y[j] - y[i]) / (t[j] - t[i]) for i in eachindex(t) for j in eachindex(t) if j > i && t[j] != t[i]]
	return median(slopes)
end

"""
    low_flows(days, flow)

The low flows of each calendar year of a series of daily flows (`days`, dates, and `flow`) with a flow on every day of
the year: the lowest mean of 3 consecutive days (VCN3), the lowest mean of 10 consecutive days (VCN10), the lowest
monthly mean flow (QMNA) and its month. Returns `(; year, vcn3, vcn10, qmna, month)`, a value for each complete year.
"""
function low_flows(days::AbstractVector{Date}, flow::AbstractVector{<:Union{Missing, Real}})
	out = (year = Int[], vcn3 = Float64[], vcn10 = Float64[], qmna = Float64[], month = Int[])
	for y in sort(unique(year.(days)))
		ks = sort([k for k in eachindex(days) if year(days[k]) == y && !ismissing(flow[k])]; by = k -> days[k])
		length(ks) == daysinyear(y) || continue
		q = Float64[flow[k] for k in ks]
		running(w) = minimum(mean(@view q[i:i+w-1]) for i in 1:length(q)-w+1)
		months = [mean(q[k] for k in eachindex(q) if month(Date(y) + Day(k - 1)) == m) for m in 1:12]
		push!(out.year, y); push!(out.vcn3, running(3)); push!(out.vcn10, running(10))
		push!(out.qmna, minimum(months)); push!(out.month, argmin(months))
	end
	return out
end

"""
    flow_duration(flow)

The flow-duration curve of the flows `flow` (Vogel and Fennessey 1994): the flows from the highest to the lowest, with
the share of time each is equalled or exceeded by the Weibull plotting position i / (n + 1). Returns `(; exceedance,
flow)`.
"""
function flow_duration(flow::AbstractVector)
	q = sort(collect(skipmissing(flow)); rev = true)
	return (exceedance = [i / (length(q) + 1) for i in eachindex(q)], flow = q)
end

"""
    dry_quantile(x, period)

The value below which the yearly low flows `x` fall once in `period` years, read from their empirical distribution by
the Weibull plotting position, such as the QMNA5 of the yearly QMNA with `period` 5.
"""
dry_quantile(x::AbstractVector{<:Real}, period::Real) = quantile(x, 1 / period; alpha = 0, beta = 0)
