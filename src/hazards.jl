# Natural hazards: MODIS's burned area and Sentinel-2's burn severity, GloFAS's river discharge, earthquakes of the FDSN
# event services, the indices of extreme temperature of the ETCCDI, the tracks of tropical storms of IBTrACS and NASA's
# Global Landslide Catalog; annual extremes and their Gumbel and GEV distributions by L-moments, the magnitude of
# completeness, the b-value and the decay of aftershocks, spells of days, rain before an event and rainfall thresholds

const FLOOD_API = "https://flood-api.open-meteo.com/v1/flood"
const FDSN_SERVICES = Dict("ingv" => "https://webservices.ingv.it/fdsnws/event/1/query", "usgs" => "https://earthquake.usgs.gov/fdsnws/event/1/query",
	"emsc" => "https://www.seismicportal.eu/fdsnws/event/1/query")
const IBTRACS = "https://www.ncei.noaa.gov/data/international-best-track-archive-for-climate-stewardship-ibtracs/v04r01/access/csv"
const FDSN_LIMIT = 5000
const LANDSLIDE_CATALOG = "https://data.nasa.gov/docs/legacy/Global_Landslide_Catalog_Export/Global_Landslide_Catalog_Export_rows.csv"

# The distance in km along the great circle from the point lon, lat to the columns `lon_column`, `lat_column`, in SQL
haversine_sql(lon, lat, lon_column, lat_column) = "(2 * 6371.0088 * asin(sqrt(sin(radians($(lat_column) - ($(lat))) / 2) ^ 2 + cos(radians($(lat_column))) * cos(radians($(lat))) * sin(radians($(lon_column) - ($(lon))) / 2) ^ 2)))"

"""
    glofas_discharge(con, lon, lat, from, to; folder, table = "discharge")

The daily river discharge, in m³/s, of the cell of the Global Flood Awareness System (GloFAS, version 4, of about 5 km)
nearest the point `lon`, `lat`, from the date `from` to the date `to`, through Open-Meteo's Flood API, without an
account: the daily mean of the discharge of the river through the cell, simulated by the hydrological model of GloFAS
from the weather of a reanalysis, from 1984 on. The CSV file is downloaded once into `folder`; the table `table` has a
column `day` and a column `discharge`, with no value on the days the API has none. When Open-Meteo's limit of
requests a minute is reached, it tries again a minute later. Returns `(; days, longitude, latitude)`: the number of
days with a value, and the centre of the cell of GloFAS.
"""
function glofas_discharge(con, lon::Real, lat::Real, from::Date, to::Date; folder::AbstractString, table::AbstractString = "discharge")
	file = joinpath(mkpath(folder), "glofas_$(round(lon; digits = 4))_$(round(lat; digits = 4))_$(Dates.format(from, "yyyymmdd"))_$(Dates.format(to, "yyyymmdd")).csv")
	open_meteo(file, "$(FLOOD_API)?latitude=$(lat)&longitude=$(lon)&start_date=$(from)&end_date=$(to)&daily=river_discharge&format=csv"; source = "Open-Meteo's Flood API")
	cell = split(readlines(file)[2], ",")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(file))', skip = 3, header = true, names = ['day', 'discharge'],
		nullstr = 'NaN', types = {'day': 'DATE', 'discharge': 'DOUBLE'}) ORDER BY day""")
	return (; days = scalar(con, "SELECT count(discharge) FROM $(table)"), longitude = parse(Float64, cell[2]), latitude = parse(Float64, cell[1]))
end

"""
    annual_maxima(days, values; lowest = false, first_month = 1, least = 0.9)

The largest of the `values` of each year of the dates `days` (with `lowest`, the smallest), leaving out the values that
are `missing` or NaN and the years with values on fewer than `least` of their days. A year starts on the first day of
the month `first_month` (10 for the water years of October to September) and is named by the calendar year it starts
in. Returns `(; years, values, days)`: the years kept, their extremes and the dates of the extremes (the first, when
two days share it).
"""
function annual_maxima(days::AbstractVector{Date}, values::AbstractVector; lowest::Bool = false, first_month::Integer = 1, least::Real = 0.9)
	length(days) == length(values) || throw(ArgumentError("days and values have the same length"))
	year_of(d) = month(d) >= first_month ? year(d) : year(d) - 1
	best = Dict{Int, Tuple{Float64, Date}}()
	counted = Dict{Int, Int}()
	for (d, v) in zip(days, values)
		(ismissing(v) || isnan(v)) && continue
		y = year_of(d)
		counted[y] = get(counted, y, 0) + 1
		if !haskey(best, y) || (lowest ? v < best[y][1] : v > best[y][1])
			best[y] = (Float64(v), d)
		end
	end
	length_of(y) = Dates.value(Date(y + 1, first_month, 1) - Date(y, first_month, 1))
	years = sort([y for y in keys(best) if counted[y] >= least * length_of(y)])
	return (; years, values = [best[y][1] for y in years], days = [best[y][2] for y in years])
end

"""
    lmoments(x)

The first three sample L-moments of `x` and the L-skewness, from the unbiased estimators of the probability-weighted
moments b₀, b₁ and b₂ (Hosking 1990): l₁ = b₀, l₂ = 2b₁ − b₀, l₃ = 6b₂ − 6b₁ + b₀ and t₃ = l₃ / l₂. Returns
`(; l1, l2, l3, t3)`.
"""
function lmoments(x::AbstractVector{<:Real})
	n = length(x)
	n >= 3 || throw(ArgumentError("the L-moments need three values at least"))
	s = sort(Float64.(x))
	b0 = sum(s) / n
	b1 = sum((j - 1) / (n - 1) * s[j] for j in 1:n) / n
	b2 = sum((j - 1) * (j - 2) / ((n - 1) * (n - 2)) * s[j] for j in 1:n) / n
	l1, l2, l3 = b0, 2b1 - b0, 6b2 - 6b1 + b0
	return (; l1, l2, l3, t3 = l3 / l2)
end

"""
    gumbel_fit(x)

The Gumbel distribution of the annual extremes `x` by the method of L-moments (Hosking 1990): the scale α = l₂ / ln 2
and the location ξ = l₁ − γα, γ being Euler's constant. Returns `(; location, scale)`.
"""
function gumbel_fit(x::AbstractVector{<:Real})
	m = lmoments(x)
	scale = m.l2 / log(2)
	return (; location = m.l1 - Base.MathConstants.eulergamma * scale, scale)
end

"""
    gev_fit(x)

The generalized extreme-value distribution of the annual extremes `x` by the method of probability-weighted moments of
Hosking, Wallis and Wood (1985): the shape k from the L-skewness by their approximation k = 7.8590z + 2.9554z², with
z = 2 / (3 + t₃) − ln 2 / ln 3, then the scale α = l₂k / ((1 − 2⁻ᵏ) Γ(1 + k)) and the location
ξ = l₁ + α(Γ(1 + k) − 1) / k. The shape keeps their sign: negative for a tail without an upper bound, heavier than the
Gumbel distribution's, positive for a bounded one. Returns `(; location, scale, shape)`.
"""
function gev_fit(x::AbstractVector{<:Real})
	m = lmoments(x)
	z = 2 / (3 + m.t3) - log(2) / log(3)
	k = 7.8590z + 2.9554z^2
	abs(k) < 1e-9 && return (; gumbel_fit(x)..., shape = 0.0)
	scale = m.l2 * k / ((1 - 2.0^-k) * gamma(1 + k))
	return (; location = m.l1 + scale * (gamma(1 + k) - 1) / k, scale, shape = k)
end

"""
    return_level(fit, T)

The value exceeded on average once in `T` years, the quantile of probability 1 − 1/T of the distribution `fit` of the
annual maxima (from [`gumbel_fit`](@ref) or [`gev_fit`](@ref)): ξ − α ln(−ln(1 − 1/T)) for the Gumbel distribution,
ξ + α(1 − (−ln(1 − 1/T))ᵏ) / k for the generalized extreme-value distribution.
"""
function return_level(fit::NamedTuple, T::Real)
	T > 1 || throw(ArgumentError("the return period is more than 1 year"))
	y = -log(1 - 1 / T)
	k = get(fit, :shape, 0.0)
	return k == 0 ? fit.location - fit.scale * log(y) : fit.location + fit.scale * (1 - y^k) / k
end

"""
    return_period(fit, x)

The number of years in which the annual maximum exceeds `x` once on average, 1 / (1 − F(x)), F being the distribution
`fit` (from [`gumbel_fit`](@ref) or [`gev_fit`](@ref)); `Inf` above the upper bound of a generalized extreme-value
distribution of positive shape.
"""
function return_period(fit::NamedTuple, x::Real)
	k = get(fit, :shape, 0.0)
	z = (x - fit.location) / fit.scale
	if k == 0
		F = exp(-exp(-z))
	else
		u = 1 - k * z
		F = u <= 0 ? (k > 0 ? 1.0 : 0.0) : exp(-u^(1 / k))
	end
	return F >= 1 ? Inf : 1 / (1 - F)
end

"""
    empirical_return_period(x)

The return period of each value of `x` from its rank, by Gringorten's plotting position: the value of rank i of n in
increasing order is not exceeded with the probability (i − 0.44) / (n + 0.12), and its return period is one over the
probability of exceeding it. Returns the periods in the order of `x`.
"""
function empirical_return_period(x::AbstractVector{<:Real})
	n = length(x)
	ranks = invperm(sortperm(x))
	return [1 / (1 - (i - 0.44) / (n + 0.12)) for i in ranks]
end

"""
    fdsn_events(con, lon, lat; radius = 50, from, to, minmagnitude = 2.0, service = "ingv", folder, table = "events")

The earthquakes within `radius` km of the point `lon`, `lat`, from the date `from` to the date `to`, of magnitude
`minmagnitude` or more, from the FDSN event web service of `service`, without an account: `"ingv"`, the Istituto
Nazionale di Geofisica e Vulcanologia (Italy and the lands around it), `"usgs"`, the U.S. Geological Survey's ComCat (the
world), or `"emsc"`, the European-Mediterranean Seismological Centre's Seismic Portal (the world). Each year is asked
for on its own, an interval of 4,500 events or more in two halves, until none comes near the 5,000 asked for at most,
and kept in `folder` (the current year under today's date). The table `table` has a row for each event, once:
`id`, `time` (UTC), `latitude`, `longitude`, `depth` (km), `magnitude`, `magnitude_type`, `place` and `km`, the
distance from the point. Returns the number of events.
"""
function fdsn_events(con, lon::Real, lat::Real; radius::Real = 50, from::Date, to::Date, minmagnitude::Real = 2.0, service::AbstractString = "ingv",
		folder::AbstractString, table::AbstractString = "events")
	haskey(FDSN_SERVICES, service) || throw(ArgumentError("service is one of $(join(sort(collect(keys(FDSN_SERVICES))), ", "))"))
	mkpath(folder)
	files = String[]
	stem = "$(service)_$(round(lon; digits = 4))_$(round(lat; digits = 4))_$(radius)_$(minmagnitude)"
	# An interval is asked for with a limit of FDSN_LIMIT events; one that comes near it is split in two halves, which overlap
	# by a second, since a service may stop short of the limit it was given
	function interval!(first_time::DateTime, last_time::DateTime, stamp)
		start, stop = Dates.format(first_time, "yyyy-mm-ddTHH:MM:SS"), Dates.format(last_time, "yyyy-mm-ddTHH:MM:SS")
		file = joinpath(folder, "$(stem)_$(replace(start, ":" => ""))_$(replace(stop, ":" => ""))$(stamp).txt")
		isfile(file) || fetched("$(FDSN_SERVICES[service])?format=text&starttime=$(start)&endtime=$(stop)&latitude=$(lat)&longitude=$(lon)&maxradius=$(radius / 111.19493)" *
			"&minmagnitude=$(minmagnitude)&orderby=time-asc&limit=$(FDSN_LIMIT)", file; source = "the FDSN event service of $(uppercase(service))", headers = [AGENT], empty = (204,))
		if count(line -> !startswith(line, "#") && !isempty(line), eachline(file)) >= 0.9FDSN_LIMIT && last_time - first_time > Second(2)
			middle = first_time + Second(fld(Dates.value(last_time - first_time), 2000))
			interval!(first_time, middle, stamp)
			interval!(middle, last_time, stamp)
		elseif filesize(file) > 0
			push!(files, file)
		end
	end
	for y in year(from):year(to)
		interval!(DateTime(max(from, Date(y, 1, 1))), DateTime(min(to, Date(y, 12, 31))) + Second(86399), y == year(today()) ? "_$(today())" : "")
	end
	names = "['id', 'time', 'latitude', 'longitude', 'depth', 'author', 'catalog', 'contributor', 'contributor_id', 'magnitude_type', 'magnitude', 'magnitude_author', 'place', 'event_type']"
	source = isempty(files) ? "(SELECT NULL AS id, NULL AS time, NULL AS latitude, NULL AS longitude, NULL AS depth, NULL AS magnitude_type, NULL AS magnitude, NULL AS place WHERE false)" :
		"read_csv($(sqllist(files)), delim = '|', skip = 1, header = false, names = $(names), all_varchar = true, null_padding = true, quote = '')"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS
		SELECT id, TRY_CAST(replace(time, 'Z', '') AS TIMESTAMP) AS time, TRY_CAST(latitude AS DOUBLE) AS latitude, TRY_CAST(longitude AS DOUBLE) AS longitude,
			TRY_CAST(depth AS DOUBLE) AS depth, TRY_CAST(magnitude AS DOUBLE) AS magnitude, magnitude_type, place,
			$(haversine_sql(lon, lat, "TRY_CAST(longitude AS DOUBLE)", "TRY_CAST(latitude AS DOUBLE)")) AS km
		FROM $(source)
		QUALIFY row_number() OVER (PARTITION BY id) = 1
		ORDER BY time""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    completeness_magnitude(m; bin = 0.1, correction = 0.2)

The magnitude of completeness of the magnitudes `m` by maximum curvature (Wiemer and Wyss 2000): the bin of width `bin`
that holds the most events, plus `correction`, which Woessner and Wiemer (2005) found to make up for the method's
underestimate.
"""
function completeness_magnitude(m::AbstractVector{<:Real}; bin::Real = 0.1, correction::Real = 0.2)
	isempty(m) && throw(ArgumentError("no magnitudes"))
	bins = round.(Int, m ./ bin)
	counts = Dict{Int, Int}()
	foreach(b -> counts[b] = get(counts, b, 0) + 1, bins)
	mode_bin = minimum(b for (b, c) in counts if c == maximum(values(counts)))
	return round(mode_bin * bin + correction; digits = 6)
end

"""
    b_value(m; completeness, bin = 0.1)

The b-value of the Gutenberg-Richter relation, log₁₀ N = a − bM, from the magnitudes `m` of `completeness` or more, by
maximum likelihood (Aki 1965), with Utsu's correction for magnitudes rounded to bins of width `bin`:
b = log₁₀ e / (mean − (completeness − bin / 2)); its standard deviation by Shi and Bolt (1982),
2.30b² √(Σ(M − mean)² / (n(n − 1))); and a, such that 10ᵃ⁻ᵇᴹ is the number of events of M or more, completeness and
above. Returns `(; b, sd, a, n)`.
"""
function b_value(m::AbstractVector{<:Real}; completeness::Real, bin::Real = 0.1)
	kept = Float64[x for x in m if x >= completeness - 1e-9]
	n = length(kept)
	n >= 2 || throw(ArgumentError("fewer than two events of the magnitude of completeness or more"))
	mean_m = sum(kept) / n
	b = log10(exp(1)) / (mean_m - (completeness - bin / 2))
	sd = 2.30 * b^2 * sqrt(sum((kept .- mean_m) .^ 2) / (n * (n - 1)))
	return (; b, sd, a = log10(n) + b * completeness, n)
end

"""
    omori_fit(t; start = 0, stop = maximum(t))

The modified Omori law of the rate of aftershocks, n(t) = K / (t + c)ᵖ, fitted by maximum likelihood (Ogata 1983) to
the times `t` of the aftershocks after the main shock (in days, or any unit), those from `start` to `stop`: for given c
and p, K = N / ∫ (t + c)⁻ᵖ dt over the interval, and c and p maximize the log-likelihood that is left, found by the
simplex of Nelder and Mead within c of 10⁻⁶ to the length of the interval and p of 0.2 to 3. Returns
`(; K, c, p, n, loglikelihood)`.
"""
function omori_fit(t::AbstractVector{<:Real}; start::Real = 0, stop::Real = maximum(t))
	times = Float64[x for x in t if start < x <= stop]
	n = length(times)
	n >= 3 || throw(ArgumentError("fewer than three aftershocks in the interval"))
	integral(c, p) = abs(1 - p) < 1e-9 ? log((stop + c) / (start + c)) : ((stop + c)^(1 - p) - (start + c)^(1 - p)) / (1 - p)
	function profile(c, p)
		(1e-6 <= c <= stop - start && 0.2 <= p <= 3) || return -Inf  # the bounds keep the search away from overflow
		A = integral(c, p)
		return isfinite(A) && A > 0 ? n * log(n / A) - n - p * sum(log.(times .+ c)) : -Inf
	end
	best = nelder_mead(θ -> -profile(exp(θ[1]), θ[2]), [log(0.05), 1.0]; step = [1.0, 0.2])
	c, p = exp(best[1]), best[2]
	return (; K = n / integral(c, p), c, p, n, loglikelihood = profile(c, p))
end

# The minimum of f from x0 by the simplex of Nelder and Mead, with the usual coefficients
function nelder_mead(f, x0::Vector{Float64}; step::Vector{Float64}, tolerance::Real = 1e-10, iterations::Integer = 5000)
	d = length(x0)
	simplex = vcat([x0], [x0 .+ step[i] .* (1:d .== i) for i in 1:d])
	values = [f(x) for x in simplex]
	for _ in 1:iterations
		order = sortperm(values)
		simplex, values = simplex[order], values[order]
		abs(values[end] - values[1]) <= tolerance * (abs(values[1]) + tolerance) && break
		centre = sum(simplex[1:d]) / d
		reflected = centre .+ (centre .- simplex[end])
		fr = f(reflected)
		if fr < values[1]
			expanded = centre .+ 2 .* (centre .- simplex[end])
			fe = f(expanded)
			simplex[end], values[end] = fe < fr ? (expanded, fe) : (reflected, fr)
		elseif fr < values[d]
			simplex[end], values[end] = reflected, fr
		else
			contracted = centre .+ 0.5 .* (simplex[end] .- centre)
			fc = f(contracted)
			if fc < values[end]
				simplex[end], values[end] = contracted, fc
			else
				for i in 2:(d + 1)
					simplex[i] = simplex[1] .+ 0.5 .* (simplex[i] .- simplex[1])
					values[i] = f(simplex[i])
				end
			end
		end
	end
	return simplex[argmin(values)]
end

# The day of the year of the date `d` on the calendar of a leap year, 1 to 366
calendar_day(d::Date) = dayofyear(Date(2000, month(d), day(d)))

"""
    calendar_percentile(days, values; base = (1961, 1990), percentile = 90, window = 5)

The `percentile` of the `values` of each day of the calendar, 1 to 366 (29 February the 60th), over the years of `base`,
taking the days of a window of `window` days centred on it in each year, as the indices of the ETCCDI define their
thresholds (Zhang et al. 2011), without the bootstrap they use for the years of the base period. Returns a vector of 366.
"""
function calendar_percentile(days::AbstractVector{Date}, values::AbstractVector; base = (1961, 1990), percentile::Real = 90, window::Integer = 5)
	half = window ÷ 2
	pools = [Float64[] for _ in 1:366]
	for (d, v) in zip(days, values)
		(base[1] <= year(d) <= base[2] && !ismissing(v) && !isnan(v)) || continue
		foreach(o -> push!(pools[calendar_day(d + Day(o))], v), -half:half)
	end
	any(isempty, pools) && throw(ArgumentError("the base period $(base[1]) to $(base[2]) has no values for some days of the calendar"))
	return [quantile(p, percentile / 100) for p in pools]
end

"""
    spells(days, values, thresholds; above = true, minimum = 6)

The spells of at least `minimum` consecutive days whose value is above the threshold of its day of the calendar
(`thresholds`, 366 values from [`calendar_percentile`](@ref)), or below it with `above = false`, as the ETCCDI count
warm and cold spells (Zhang et al. 2011). `days` are in order; a day missing or without a value ends a spell. Returns
`(; starts, lengths, extremes)`: the first day, the number of days and the highest value (the lowest, below) of each.
"""
function spells(days::AbstractVector{Date}, values::AbstractVector, thresholds::AbstractVector{<:Real}; above::Bool = true, minimum::Integer = 6)
	starts, lengths, extremes = Date[], Int[], Float64[]
	run_start, run_length, run_extreme = 0, 0, 0.0
	close_run() = run_length >= minimum && (push!(starts, days[run_start]); push!(lengths, run_length); push!(extremes, run_extreme))
	for k in eachindex(days)
		v = values[k]
		hit = !ismissing(v) && !isnan(v) && (above ? v > thresholds[calendar_day(days[k])] : v < thresholds[calendar_day(days[k])])
		if hit && run_length > 0 && days[k] - days[k - 1] == Day(1)
			run_length += 1
			run_extreme = above ? max(run_extreme, v) : min(run_extreme, v)
		else
			close_run()
			run_start, run_length, run_extreme = hit ? (k, 1, Float64(v)) : (0, 0, 0.0)
		end
	end
	close_run()
	return (; starts, lengths, extremes)
end

"""
    climate_indices(days, tmax, tmin; base = (1961, 1990))

Indices of extreme temperature of the ETCCDI (Zhang et al. 2011) for each year of the daily highest and lowest
temperatures `tmax` and `tmin` (°C), the years with both on 350 days or more: summer days (TX > 25 °C), tropical nights
(TN > 20 °C), frost days (TN < 0 °C), ice days (TX < 0 °C), TXx and TNn (the highest TX and the lowest TN), and the
warm and cold spell duration indices, the days of spells of 6 days or more with TX above its 90th percentile of the
base period, and TN below its 10th ([`calendar_percentile`](@ref), [`spells`](@ref)). Returns
`(; years, summer_days, tropical_nights, frost_days, ice_days, txx, tnn, warm_spell_days, cold_spell_days)`.
"""
function climate_indices(days::AbstractVector{Date}, tmax::AbstractVector, tmin::AbstractVector; base = (1961, 1990))
	valid(v) = !ismissing(v) && !isnan(v)
	both = [valid(tmax[k]) && valid(tmin[k]) for k in eachindex(days)]
	years = sort(unique(year.(days)))
	filter!(y -> count(k -> both[k] && year(days[k]) == y, eachindex(days)) >= 350, years)
	warm = spells(days, tmax, calendar_percentile(days, tmax; base, percentile = 90))
	cold = spells(days, tmin, calendar_percentile(days, tmin; base, percentile = 10); above = false)
	spell_days(s, y) = sum((count(d -> year(d) == y, s.starts[i] .+ Day.(0:(s.lengths[i] - 1))) for i in eachindex(s.starts)); init = 0)
	of_year(y) = [k for k in eachindex(days) if both[k] && year(days[k]) == y]
	index(f) = [f(of_year(y)) for y in years]
	return (; years, summer_days = index(ks -> count(k -> tmax[k] > 25, ks)), tropical_nights = index(ks -> count(k -> tmin[k] > 20, ks)),
		frost_days = index(ks -> count(k -> tmin[k] < 0, ks)), ice_days = index(ks -> count(k -> tmax[k] < 0, ks)),
		txx = index(ks -> maximum(Float64(tmax[k]) for k in ks)), tnn = index(ks -> minimum(Float64(tmin[k]) for k in ks)),
		warm_spell_days = [spell_days(warm, y) for y in years], cold_spell_days = [spell_days(cold, y) for y in years])
end

"""
    ibtracs(con, basin = "SI"; folder, table = "tracks")

The best tracks of the tropical cyclones of a basin from IBTrACS, the International Best Track Archive for Climate
Stewardship (version 4, NOAA's National Centers for Environmental Information), without an account: `basin` is `"NA"`
(North Atlantic), `"SA"` (South Atlantic), `"EP"` (eastern North Pacific), `"WP"` (western North Pacific), `"SP"`
(South Pacific), `"SI"` (South Indian), `"NI"` (North Indian) or `"ALL"`. The CSV file is downloaded once into `folder`
(remove it for a newer copy). The table `table` has a row for each position of the main track of each storm, every three
hours: `sid`, `name`, `season`, `time` (UTC), `nature` (TS tropical, ET extratropical, DS disturbance, SS subtropical, MX
mixed, NR not reported), `latitude`, `longitude`, `wmo_wind` (knots, from the agency of the WMO in charge, `wmo_agency`,
averaged over its own period), `wmo_pressure` (hPa), `usa_wind` (knots, 1-minute sustained, from the agencies of the
United States), `usa_pressure`, `usa_sshs` (their Saffir-Simpson category) and `dist2land` (km). Returns the number of
storms.
"""
function ibtracs(con, basin::AbstractString = "SI"; folder::AbstractString, table::AbstractString = "tracks")
	basin in ("NA", "SA", "EP", "WP", "SP", "SI", "NI", "ALL") || throw(ArgumentError("basin is NA, SA, EP, WP, SP, SI, NI or ALL"))
	file = cached("$(IBTRACS)/ibtracs.$(basin).list.v04r01.csv", joinpath(mkpath(folder), "ibtracs.$(basin).list.v04r01.csv"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS
		SELECT SID AS sid, NAME AS name, CAST(SEASON AS INTEGER) AS season, CAST(ISO_TIME AS TIMESTAMP) AS time, NATURE AS nature,
			CAST(LAT AS DOUBLE) AS latitude, CAST(LON AS DOUBLE) AS longitude, TRY_CAST(WMO_WIND AS DOUBLE) AS wmo_wind, TRY_CAST(WMO_PRES AS DOUBLE) AS wmo_pressure,
			nullif(trim(WMO_AGENCY), '') AS wmo_agency, TRY_CAST(USA_WIND AS DOUBLE) AS usa_wind, TRY_CAST(USA_PRES AS DOUBLE) AS usa_pressure,
			TRY_CAST(USA_SSHS AS INTEGER) AS usa_sshs, TRY_CAST(DIST2LAND AS DOUBLE) AS dist2land
		FROM read_csv('$(quoted(file))', header = true, all_varchar = true)
		WHERE SEASON <> 'Year' AND TRACK_TYPE = 'main'
		ORDER BY sid, time""")
	return scalar(con, "SELECT count(DISTINCT sid) FROM $(table)")
end

"""
    saffir_simpson(knots)

The category of the Saffir-Simpson hurricane wind scale of a 1-minute sustained wind of `knots`: 1 from 64 kt, 2 from 83,
3 from 96, 4 from 113 and 5 from 137 kt; 0 for a tropical storm (34 to 63 kt) and −1 for a tropical depression (under
34 kt), as IBTrACS writes them; `missing` for no wind.
"""
saffir_simpson(knots::Missing) = missing
saffir_simpson(knots::Real) = knots >= 137 ? 5 : knots >= 113 ? 4 : knots >= 96 ? 3 : knots >= 83 ? 2 : knots >= 64 ? 1 : knots >= 34 ? 0 : -1

"""
    storms_near(con, lon, lat; radius = 200, from = 1980, to = 9999, table = "tracks", result = "storms")

The storms of the table `table` ([`ibtracs`](@ref)) of the seasons `from` to `to` whose track passes within `radius` km of
the point `lon`, `lat`: the table `result` has a row for each, `sid`, `name`, `season`, `closest_km` (the least
distance of a position of the track from the point), `closest_time`, `usa_wind` and `wmo_wind` (the strongest wind of
the storm, in knots, at the positions within `radius`), `pressure` (the lowest central pressure there, the WMO's or else
the United States'), `category` (the Saffir-Simpson category of `usa_wind`, [`saffir_simpson`](@ref)), and `nature`, at
the closest position. The wind is that of the storm, not that at the point. Returns the number of storms.
"""
function storms_near(con, lon::Real, lat::Real; radius::Real = 200, from::Integer = 1980, to::Integer = 9999, table::AbstractString = "tracks",
		result::AbstractString = "storms")
	km = haversine_sql(lon, lat, "longitude", "latitude")
	near = "$(km) <= $(radius)"
	category(w) = "CASE WHEN $(w) IS NULL THEN NULL WHEN $(w) >= 137 THEN 5 WHEN $(w) >= 113 THEN 4 WHEN $(w) >= 96 THEN 3 WHEN $(w) >= 83 THEN 2 WHEN $(w) >= 64 THEN 1 WHEN $(w) >= 34 THEN 0 ELSE -1 END"
	box = radius / 111.0 + 0.5
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(result) AS
		SELECT sid, any_value(name) AS name, any_value(season) AS season, min($(km)) AS closest_km, arg_min(time, $(km)) AS closest_time,
			max(usa_wind) FILTER ($(near)) AS usa_wind, max(wmo_wind) FILTER ($(near)) AS wmo_wind,
			min(coalesce(wmo_pressure, usa_pressure)) FILTER ($(near)) AS pressure, $(category("max(usa_wind) FILTER ($(near))")) AS category,
			arg_min(nature, $(km)) AS nature
		FROM $(table)
		WHERE season BETWEEN $(from) AND $(to) AND abs(latitude - ($(lat))) <= $(box)
		GROUP BY sid
		HAVING min($(km)) <= $(radius)
		ORDER BY closest_time""")
	return scalar(con, "SELECT count(*) FROM $(result)")
end

"""
    landslide_catalog(con; folder, table = "landslides", near = nothing)

NASA's Global Landslide Catalog (Kirschbaum et al. 2010; 2015), the landslides reported in the media, disaster
databases, scientific reports and other sources, from the one-time export NASA published on data.nasa.gov, which holds
landslides of 1988 to 2017, most from 2007 on, without an account. The
CSV file is downloaded once into `folder`. The table `table` has a row for each landslide: `id`, `date`, `title`,
`location`, `accuracy_km` (how near the point is to the place: 0 for exact, missing when not known), `category`
(landslide, mudslide, debris flow, rock fall…), `trigger` (downpour, monsoon, tropical cyclone, earthquake…), `size`,
`setting`, `fatalities`, `injuries`, `country`, `admin` (the first administrative division), `longitude` and `latitude`.
With `near = (lon, lat, radius)`, only the landslides within `radius` km of the point are kept, with their distance `km`.
Returns the number of landslides.
"""
function landslide_catalog(con; folder::AbstractString, table::AbstractString = "landslides", near = nothing)
	file = cached(LANDSLIDE_CATALOG, joinpath(mkpath(folder), "Global_Landslide_Catalog_Export_rows.csv"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS
		SELECT TRY_CAST(event_id AS INTEGER) AS id, CAST(strptime(event_date, '%m/%d/%Y %I:%M:%S %p') AS DATE) AS date, event_title AS title,
			location_description AS location,
			CASE WHEN location_accuracy = 'exact' THEN 0.0 ELSE TRY_CAST(regexp_extract(location_accuracy, '^([0-9]+)km\$', 1) AS DOUBLE) END AS accuracy_km,
			nullif(landslide_category, '') AS category, nullif(landslide_trigger, '') AS trigger, nullif(landslide_size, '') AS size,
			nullif(landslide_setting, '') AS setting, TRY_CAST(fatality_count AS INTEGER) AS fatalities, TRY_CAST(injury_count AS INTEGER) AS injuries,
			nullif(country_name, '') AS country, nullif(admin_division_name, '') AS admin, TRY_CAST(longitude AS DOUBLE) AS longitude, TRY_CAST(latitude AS DOUBLE) AS latitude
		FROM read_csv('$(quoted(file))', header = true, all_varchar = true, strict_mode = false)
		WHERE TRY_CAST(longitude AS DOUBLE) IS NOT NULL AND TRY_CAST(latitude AS DOUBLE) IS NOT NULL AND event_date IS NOT NULL
		ORDER BY date""")
	if near !== nothing
		lon, lat, radius = near
		DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) AS SELECT * FROM (SELECT *, $(haversine_sql(lon, lat, "longitude", "latitude")) AS km FROM $(table)) WHERE km <= $(radius) ORDER BY date")
	end
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    era5_before(con, lons, lats, dates; days = 60, variables = ("precipitation_sum",), folder, table = "before")

The daily weather of ERA5 ([`era5_daily`](@ref)) at each point `lons[k]`, `lats[k]` on the `days` days that end on the
date `dates[k]`, one request for each point, kept in `folder`. The table `table` has a row for each day of each point:
`event` (k), `day`, `lag` (0 on the date, 1 on the day before…) and a column for each variable. Returns the number of
rows.
"""
function era5_before(con, lons::AbstractVector{<:Real}, lats::AbstractVector{<:Real}, dates::AbstractVector{Date}; days::Integer = 60,
		variables = ("precipitation_sum",), folder::AbstractString, table::AbstractString = "before")
	length(lons) == length(lats) == length(dates) || throw(ArgumentError("lons, lats and dates have the same length"))
	columns = join(variables, ", ")
	DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) (event INTEGER, day DATE, lag INTEGER, $(join(("$(v) DOUBLE" for v in variables), ", ")))")
	for k in eachindex(lons)
		era5_daily(con, lons[k], lats[k], dates[k] - Day(days - 1), dates[k]; variables, folder, table = "_era5_before")
		DBInterface.execute(con, "INSERT INTO $(table) SELECT $(k), day, date_diff('day', day, DATE '$(dates[k])'), $(columns) FROM _era5_before")
	end
	DBInterface.execute(con, "DROP TABLE IF EXISTS _era5_before")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    rain_event(rain; dry_days = 2, wet = 1.0)

The rainfall event that ends on the last day of the daily rain `rain` (mm, in order, the last day that of a landslide):
the spell of rain, at least `wet` mm a day, that ends within `dry_days` days of the last day, taken back to the first wet
day after `dry_days` dry days in a row, and on to the last day, as the cumulated event rainfall E and the duration D of
the rainfall thresholds of Brunetti et al. (2010) are measured, here in days. Returns `(; duration, total, truncated)`:
D in days (0 when no rain fell in the last `dry_days` days), E in mm, and whether the series began before the event did.
"""
function rain_event(rain::AbstractVector{<:Real}; dry_days::Integer = 2, wet::Real = 1.0)
	n = length(rain)
	last_wet = findlast(>=(wet), rain)
	(last_wet === nothing || last_wet < n - dry_days + 1) && return (; duration = 0, total = 0.0, truncated = false)
	first_wet, dry_run = last_wet, 0
	for k in (last_wet - 1):-1:1
		if rain[k] >= wet
			first_wet, dry_run = k, 0
		else
			dry_run += 1
			dry_run == dry_days && return (; duration = n - first_wet + 1, total = Float64(sum(rain[first_wet:n])), truncated = false)
		end
	end
	return (; duration = n - first_wet + 1, total = Float64(sum(rain[first_wet:n])), truncated = true)
end

"""
    power_threshold(duration, total; exceedance = 0.05)

A rainfall threshold E = αDᵞ for the cumulated event rainfall `total` (mm) and the duration `duration` of the rainfall
events that ended in landslides, by the frequentist method of Brunetti et al. (2010): the line fitted by least squares
to log₁₀ E against log₁₀ D, then moved down by the residual below which lie `exceedance` of the events, here the
empirical quantile of the residuals. Events with no duration or no rain are left out. Returns
`(; alpha, gamma, threshold_alpha, n)`: the fitted line and the α of the threshold, which has the same γ.
"""
function power_threshold(duration::AbstractVector{<:Real}, total::AbstractVector{<:Real}; exceedance::Real = 0.05)
	kept = [k for k in eachindex(duration) if duration[k] > 0 && total[k] > 0]
	length(kept) >= 3 || throw(ArgumentError("fewer than three events with rain"))
	x, y = log10.(Float64.(duration[kept])), log10.(Float64.(total[kept]))
	mx, my = sum(x) / length(x), sum(y) / length(y)
	sxx = sum((x .- mx) .^ 2)
	sxx > 0 || throw(ArgumentError("the events all have the same duration"))
	slope = sum((x .- mx) .* (y .- my)) / sxx
	intercept = my - slope * mx
	shift = quantile(y .- (intercept .+ slope .* x), exceedance)
	return (; alpha = 10^intercept, gamma = slope, threshold_alpha = 10^(intercept + shift), n = length(kept))
end

"""
    frequency_ratio(at_events, everywhere, classes)

The frequency ratio of each of `classes` (Lee and Pradhan 2007): the share of the events in the class (`at_events`, the
class of the place of each event) over the share of the area in it (`everywhere`, the class of every cell). Above 1, a
class holds more events than its area; NaN for a class with no area.
"""
function frequency_ratio(at_events::AbstractVector, everywhere::AbstractVector, classes::AbstractVector)
	n_events, n_cells = length(at_events), length(everywhere)
	return [count(==(c), everywhere) == 0 ? NaN : (count(==(c), at_events) / n_events) / (count(==(c), everywhere) / n_cells) for c in classes]
end

"""
    burned_area(lon, lat; from, to, radius = 25000, cell = 500, folder)

The burned area of MODIS (MCD64A1, collection 6.1, of 500 m: Giglio et al. 2018) in a square of `radius` metres each side
of the point `lon`, `lat`, on a grid of `cell` metres of the point's UTM zone, by the nearest cell, from the month of the
date `from` to that of `to`, read through Microsoft's Planetary Computer (its STAC catalogue and a token that needs no
account): only the window of the square of each month's Burn_Date, kept in `folder` as GeoTIFFs. Returns
`(; day, cell, months, absent, unmapped, x, y, epsg)`: the date each cell burned and its index in the grid (a cell
burned twice appears twice), the months read, those the catalogue lacks, the cells of each month MODIS could not map,
the UTM coordinates of the centres of the columns and rows (a row for each row of cells from north to south), and the
EPSG code of the zone. Needs ArchGDAL.jl loaded.
"""
function burned_area end

"""
    burn_severity(con, lon, lat; before, after, radius = 10000, cell = 20, cloud = 30, folder, table = "scenes")

The difference of the Normalized Burn Ratio (Key and Benson 2006), dNBR = NBR before − NBR after, with
NBR = (nir − swir) / (nir + swir) from Sentinel-2's bands B8A and B12, in each cell of `cell` metres of a square of `radius`
metres each side of the point `lon`, `lat`: the median NBR over the scenes of Earth Search acquired in the dates
`before` (a pair, first and last) and in the dates `after`, with no more than `cloud` per cent of cloud, each cell
counted only where the scene classification sees it clearly, as [`season_ndvi`](@ref) does. Returns
`(; dnbr, before, after, scenes, x, y, epsg)`: the dNBR (NaN where either period has no clear view), the two medians,
the scenes read in each period, the UTM coordinates of the centres of the columns and rows, and the EPSG code of the
zone. Needs ArchGDAL.jl loaded.
"""
function burn_severity end
