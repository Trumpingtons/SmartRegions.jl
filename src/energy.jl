# Smart buildings and energy grids: the meters and weather of the Building Data Genome 2, the load shape of a day, the
# time-of-week-and-temperature baseline of a building, the variations of a heat load, the output of a photovoltaic
# system from PVGIS, a battery beside a load, and the electricity of France from RTE's éCO2mix

const BDG2 = "https://media.githubusercontent.com/media/buds-lab/building-data-genome-project-2/master/data"
const BDG2_METERS = ("electricity", "hotwater", "steam", "chilledwater", "gas", "solar")
const PVGIS = "https://re.jrc.ec.europa.eu/api/v5_3/seriescalc"
const ODRE = "https://odre.opendatasoft.com/api/explore/v2.1/catalog/datasets/"

"""
    bdg2_buildings(con; folder)

The buildings of the Building Data Genome 2 (BDG2), 1,636 non-residential buildings at 19 sites in North America and
Europe, from its metadata, downloaded once into `folder`: the table `buildings` (`building`, `site`, `use`,
`sub_use`, `sqm`, the floor area in square metres, `lat`, `lon`, `timezone`, `year_built`, `floors`, and
`electricity`, `hotwater`, `steam`, `chilledwater`, `gas` and `solar`, whether the building has a meter of each type)
on the DuckDB connection `con`. Returns the number of buildings.
"""
function bdg2_buildings(con; folder::AbstractString)
	file = cached("$(BDG2)/metadata/metadata.csv", joinpath(folder, "bdg2-metadata.csv"))
	has(m) = "coalesce($(m) = 'Yes', false) AS $(m)"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE buildings AS
		SELECT building_id AS building, site_id AS site, primaryspaceusage AS use, sub_primaryspaceusage AS sub_use,
			TRY_CAST(sqm AS DOUBLE) AS sqm, TRY_CAST(lat AS DOUBLE) AS lat, TRY_CAST(lng AS DOUBLE) AS lon, timezone,
			TRY_CAST(TRY_CAST(yearbuilt AS DOUBLE) AS INTEGER) AS year_built, TRY_CAST(TRY_CAST(numberoffloors AS DOUBLE) AS INTEGER) AS floors,
			$(join(has.(BDG2_METERS), ", "))
		FROM read_csv('$(quoted(file))', all_varchar = true) ORDER BY building""")
	return scalar(con, "SELECT count(*) FROM buildings")
end

"""
    bdg2_readings(con, meter, which; folder, fill = 0)

The hourly readings of the meters of type `meter` (`"electricity"`, `"hotwater"`, `"steam"`, `"chilledwater"`,
`"gas"` or `"solar"`) of the BDG2 buildings `which`: the id of a building, a vector of ids, or the id of a site, for
all its buildings with such a meter. The cleaned file of the meter type (175 MB for electricity) is downloaded once
into `folder` and kept there as Parquet, a row for each building and hour. Writes the table `readings` (`building`,
`time`, the start of the hour in the local time of the site, `kwh`, the energy of the hour, and `filled`, true for an
hour filled; the hours without a reading left out) on the DuckDB connection `con`. With `fill` above 0, each gap of a
meter of up to `fill` hours is filled by a straight line between the readings before and after it. Returns the number
of readings.
"""
function bdg2_readings(con, meter::AbstractString, which; folder::AbstractString, fill::Integer = 0)
	meter in BDG2_METERS || throw(ArgumentError("No meter type $(meter) in BDG2: $(join(BDG2_METERS, ", "))"))
	parquet = joinpath(folder, "bdg2-$(meter).parquet")
	if !isfile(parquet)
		csv = cached("$(BDG2)/meters/cleaned/$(meter)_cleaned.csv", joinpath(folder, "bdg2-$(meter).csv"))
		DBInterface.execute(con, """COPY (SELECT building, CAST(timestamp AS TIMESTAMP) AS time, TRY_CAST(kwh AS DOUBLE) AS kwh FROM
			(UNPIVOT (SELECT * FROM read_csv('$(quoted(csv))', all_varchar = true)) ON COLUMNS(* EXCLUDE timestamp) INTO NAME building VALUE kwh)
			WHERE TRY_CAST(kwh AS DOUBLE) IS NOT NULL ORDER BY building, time) TO '$(quoted(parquet)).part' (FORMAT PARQUET)""")
		mv(parquet * ".part", parquet)
		rm(csv)  # the Parquet file holds the same readings, in a fifth of the space
	end
	ids = which isa AbstractString ? [String(which)] : String.(collect(which))
	condition = length(ids) == 1 && !occursin('_', only(ids)) ? "starts_with(building, '$(quoted(only(ids)))_')" :
		"building IN ($(join(["'$(quoted(i))'" for i in ids], ", ")))"
	DBInterface.execute(con, "CREATE OR REPLACE TABLE readings AS SELECT building, time, kwh, false AS filled FROM read_parquet('$(quoted(parquet))') WHERE $(condition) ORDER BY building, time")
	if fill > 0  # each gap of up to `fill` hours filled by a straight line between the readings around it
		DBInterface.execute(con, """CREATE OR REPLACE TABLE readings AS
			WITH hours AS (SELECT s.building, unnest(generate_series(s.first, s.last, INTERVAL 1 HOUR)) AS time FROM (SELECT building, min(time) AS first, max(time) AS last FROM readings GROUP BY building) s),
			around AS (SELECT h.building, h.time, r.kwh,
				last_value(r.time IGNORE NULLS) OVER (PARTITION BY h.building ORDER BY h.time) AS t0, last_value(r.kwh IGNORE NULLS) OVER (PARTITION BY h.building ORDER BY h.time) AS k0,
				first_value(r.time IGNORE NULLS) OVER (PARTITION BY h.building ORDER BY h.time ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS t1,
				first_value(r.kwh IGNORE NULLS) OVER (PARTITION BY h.building ORDER BY h.time ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS k1
				FROM hours h LEFT JOIN readings r USING (building, time))
			SELECT building, time, coalesce(kwh, k0 + (k1 - k0) * date_diff('hour', t0, time) / date_diff('hour', t0, t1)) AS kwh, kwh IS NULL AS filled
			FROM around WHERE kwh IS NOT NULL OR date_diff('hour', t0, t1) <= $(fill) + 1 ORDER BY building, time""")
	end
	n = scalar(con, "SELECT count(*) FROM readings")
	n == 0 && error("No $(meter) readings for $(join(ids, ", ")) in BDG2")
	return n
end

"""
    bdg2_weather(con, site; folder)

The hourly weather of the BDG2 site `site`, from the weather data of the data set, downloaded once into `folder`: the
table `weather` (`time`, the start of the hour in the local time of the site, `temperature` and `dew_point`, in °C,
`wind_speed`, in m/s, and `cloud_cover`, in oktas) on the DuckDB connection `con`. Returns the number of hours.
"""
function bdg2_weather(con, site::AbstractString; folder::AbstractString)
	file = cached("$(BDG2)/weather/weather.csv", joinpath(folder, "bdg2-weather.csv"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE weather AS
		SELECT CAST(timestamp AS TIMESTAMP) AS time, TRY_CAST(airTemperature AS DOUBLE) AS temperature, TRY_CAST(dewTemperature AS DOUBLE) AS dew_point,
			TRY_CAST(windSpeed AS DOUBLE) AS wind_speed, TRY_CAST(cloudCoverage AS DOUBLE) AS cloud_cover
		FROM read_csv('$(quoted(file))', all_varchar = true) WHERE site_id = '$(quoted(site))' ORDER BY time""")
	n = scalar(con, "SELECT count(*) FROM weather")
	n == 0 && error("No weather for the site $(site) in BDG2")
	return n
end

"""
    load_shape(time, load)

The shape of the load of each day of an hourly series, by the parameters of Price (2010): the near-base and near-peak
loads, the 2.5th and 97.5th percentiles of the day's load; the high-load hours, those when the load is closer to the
near-peak load than to the near-base load; the rise time, from the latest hour before them when the load is close to
the near-base (less than near-base + 0.05 × (near-peak − near-base)) to the first high-load hour; and the fall time,
from the last high-load hour to the first hour after it when the load is close to the near-base again. Days with fewer
than 20 readings are left out. Returns `(; day, near_base, near_peak, mean, high_load_hours, rise, fall)`, a vector
each, the times in hours (`missing` when the load does not return close to its near-base that day).
"""
function load_shape(time, load)
	t, y = collect(time), Float64.(collect(load))
	order = sortperm(t)
	t, y = t[order], y[order]
	days = Date.(t)
	out = (day = Date[], near_base = Float64[], near_peak = Float64[], mean = Float64[], high_load_hours = Int[],
		rise = Union{Missing, Float64}[], fall = Union{Missing, Float64}[])
	for d in unique(days)
		k = findall(==(d), days)
		length(k) < 20 && continue
		v, h = y[k], t[k]
		base, peak = quantile(v, 0.025), quantile(v, 0.975)
		high = findall(>((base + peak) / 2), v)
		close = v .< base + 0.05 * (peak - base)
		rise = fall = missing
		if !isempty(high)
			before = findlast(close[1:first(high)-1])
			after = findfirst(close[last(high)+1:end])
			before === nothing || (rise = Dates.value(h[first(high)] - h[before]) / 3_600_000)
			after === nothing || (fall = Dates.value(h[last(high)+after] - h[last(high)]) / 3_600_000)
		end
		push!(out.day, d); push!(out.near_base, base); push!(out.near_peak, peak); push!(out.mean, Statistics.mean(v))
		push!(out.high_load_hours, length(high)); push!(out.rise, rise); push!(out.fall, fall)
	end
	return out
end

# The hour of the week of a time, 1 for Monday 0:00 to 168 for Sunday 23:00
hour_of_week(t) = 24 * (dayofweek(t) - 1) + hour(t) + 1

# The temperature split at the boundaries of the bins, as Price (2010, Equation 7) does: the parts add up to it
function temperature_parts(T, bins)
	b = sort(Float64.(collect(bins)))
	parts = [min(T, b[1])]
	for j in 1:length(b)-1
		push!(parts, clamp(T - b[j], 0, b[j+1] - b[j]))
	end
	push!(parts, max(T - b[end], 0))
	return parts
end

"""
    towt_fit(time, temperature, load; bins = [10, 15, 20, 25, 30])

The time-of-week-and-temperature model of an hourly load, as Price (2010, Equation 8) writes it, fitted by least
squares: a coefficient for each of the 168 hours of the week, and a piecewise-linear effect of the outdoor
temperature (°C), with a slope in each bin between the boundaries `bins`. Readings with a missing or non-finite
temperature or load are left out. Returns `(; week, slopes, bins, n)`, `week` the 168 coefficients (`NaN` for an hour
of the week without readings) and `slopes` the slopes of the bins, from below the first boundary to above the last;
[`towt_predict`](@ref) predicts from it.
"""
function towt_fit(time, temperature, load; bins = [10, 15, 20, 25, 30])
	t, T, y = collect(time), collect(temperature), collect(load)
	keep = [!ismissing(T[i]) && !ismissing(y[i]) && isfinite(T[i]) && isfinite(y[i]) for i in eachindex(y)]
	t, T, y = t[keep], Float64.(T[keep]), Float64.(y[keep])
	length(y) < 200 && error("Too few hours to fit the model: $(length(y))")
	w = hour_of_week.(t)
	seen = sort(unique(w))
	column = Dict(h => j for (j, h) in enumerate(seen))
	X = zeros(length(y), length(seen) + length(bins) + 1)
	for i in eachindex(y)
		X[i, column[w[i]]] = 1
		X[i, length(seen)+1:end] = temperature_parts(T[i], bins)
	end
	β = X \ y
	week = fill(NaN, 168)
	for h in seen
		week[h] = β[column[h]]
	end
	return (; week, slopes = β[length(seen)+1:end], bins = sort(Float64.(collect(bins))), n = length(y))
end

"""
    towt_predict(model, time, temperature)

The load that the model of [`towt_fit`](@ref) predicts at each `time` with the outdoor `temperature` (°C): the
coefficient of the hour of the week plus the effect of the temperature; `NaN` where the temperature is missing.
"""
function towt_predict(model, time, temperature)
	return [ismissing(T) || !isfinite(T) ? NaN : model.week[hour_of_week(t)] + temperature_parts(T, model.bins)' * model.slopes
		for (t, T) in zip(time, temperature)]
end

"""
    baseline_metrics(actual, predicted)

The two metrics of the accuracy of a baseline model that Granderson et al. (2016) found most meaningful for
measurement and verification, in percent: the normalised mean bias error, NMBE = Σ(yᵢ − ŷᵢ) / (n ȳ) × 100, positive
when the model predicts less energy than was measured, and the coefficient of variation of the root mean squared
error, CV(RMSE) = √(Σ(yᵢ − ŷᵢ)² / n) / ȳ × 100, over the pairs where both are finite. Returns `(; nmbe, cvrmse, n)`.
"""
function baseline_metrics(actual, predicted)
	pairs = [(Float64(a), Float64(p)) for (a, p) in zip(actual, predicted) if !ismissing(a) && !ismissing(p) && isfinite(a) && isfinite(p)]
	n = length(pairs)
	n == 0 && error("No pairs of actual and predicted values")
	y, ŷ = first.(pairs), last.(pairs)
	ȳ = Statistics.mean(y)
	return (; nmbe = 100 * sum(y .- ŷ) / (n * ȳ), cvrmse = 100 * sqrt(sum(abs2, y .- ŷ) / n) / ȳ, n)
end

"""
    heat_variations(time, load)

The variations of an hourly heat load, as Gadd and Werner (2013) describe them, over the days with 24 readings: the
daily variation, the heat delivered above the average load of each day, hour by hour, and the seasonal variation, the
heat delivered above the average load of the period, day by day, each as a share of the heat of the period. Returns
`(; daily, seasonal, mean, peak, heat, days)`: the two shares, the mean and the largest hourly load, the heat and the
number of days.
"""
function heat_variations(time, load)
	t, y = collect(time), Float64.(collect(load))
	days = Date.(t)
	whole = [d for d in unique(days) if count(==(d), days) == 24]
	isempty(whole) && error("No day with 24 hourly readings")
	keep = in(Set(whole)).(days)
	t, y, days = t[keep], y[keep], days[keep]
	daily_mean = Dict(d => Statistics.mean(y[days .== d]) for d in whole)
	overall = Statistics.mean(y)
	heat = sum(y)
	daily = sum(max(y[i] - daily_mean[days[i]], 0) for i in eachindex(y))
	seasonal = sum(24 * max(daily_mean[d] - overall, 0) for d in whole)
	return (; daily = daily / heat, seasonal = seasonal / heat, mean = overall, peak = maximum(y), heat, days = length(whole))
end

"""
    pvgis_hourly(con, lon, lat; peakpower = 1, loss = 14, angle = 35, aspect = 0, year = 2017, folder)

The hourly output of a grid-connected photovoltaic system at `lon`, `lat` in `year` (2005 to 2023), from the hourly
radiation data of PVGIS, the Photovoltaic Geographical Information System of the European Commission's Joint Research
Centre: `peakpower` kWp of crystalline silicon modules, `loss` percent of system losses, a fixed mounting of slope
`angle` degrees from the horizontal and `aspect` degrees from the south (90 west, −90 east), downloaded once into
`folder`. Writes the table `pv` (`time`, the start of the hour in UTC, `power`, the output in kW, `irradiance` on the
modules in W/m², and `temperature`, the air temperature at 2 m in °C) on the DuckDB connection `con`. Returns the
output of the year in kWh.
"""
function pvgis_hourly(con, lon::Real, lat::Real; peakpower::Real = 1, loss::Real = 14, angle::Real = 35, aspect::Real = 0,
		year::Integer = 2017, folder::AbstractString)
	query = "lat=$(lat)&lon=$(lon)&pvcalculation=1&peakpower=$(peakpower)&loss=$(loss)&angle=$(angle)&aspect=$(aspect)&startyear=$(year)&endyear=$(year)&outputformat=json"
	file = cached("$(PVGIS)?$(query)", joinpath(folder, "pvgis-$(round(lon; digits = 4))_$(round(lat; digits = 4))-$(peakpower)kWp-$(loss)-$(angle)-$(aspect)-$(year).json"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE pv AS
		SELECT strptime(left(h->>'time', 11), '%Y%m%d:%H') AS time, CAST(h->>'P' AS DOUBLE) / 1000 AS power,
			CAST(h->>'G(i)' AS DOUBLE) AS irradiance, CAST(h->>'T2m' AS DOUBLE) AS temperature
		FROM (SELECT unnest(CAST(CAST(content AS JSON)->'outputs'->'hourly' AS JSON[])) AS h FROM read_text('$(quoted(file))')) ORDER BY time""")
	return scalar(con, "SELECT sum(power) FROM pv")
end

"""
    battery_selfuse(load, pv; capacity, power, efficiency = 0.95, initial = 0.5)

A battery of `capacity` kWh and `power` kW beside an hourly `load` and the output `pv` of a photovoltaic system, both
in kW, run by the rule of self-consumption: each hour it charges with the output beyond the load, and discharges to
cover the load beyond the output, within its power and its charge, with `efficiency` on the way in and on the way out,
starting `initial` full. Returns `(; charge, discharge, soc, grid)`, a vector each: the energy charged and
discharged, the charge at the end of each hour, in kWh, and the power from the grid, in kW (negative when exporting).
"""
function battery_selfuse(load, pv; capacity::Real, power::Real, efficiency::Real = 0.95, initial::Real = 0.5)
	n = length(load)
	length(pv) == n || throw(ArgumentError("load and pv need the same number of hours"))
	charge, discharge, soc, grid = zeros(n), zeros(n), zeros(n), zeros(n)
	s = initial * capacity
	for t in 1:n
		net = load[t] - pv[t]
		if net < 0
			charge[t] = min(-net, power, (capacity - s) / efficiency)
			s += efficiency * charge[t]
		else
			discharge[t] = min(net, power, s * efficiency)
			s -= discharge[t] / efficiency
		end
		soc[t] = s
		grid[t] = net + charge[t] - discharge[t]
	end
	return (; charge, discharge, soc, grid)
end

"""
    battery_peakshave(load, pv; capacity, power, efficiency = 0.95, initial = 0.5)

The schedule of a battery of `capacity` kWh and `power` kW beside an hourly `load` and the output `pv` of a
photovoltaic system, both in kW, that makes the largest hourly power drawn from the grid as small as it can be, by
linear programming, with the energy drawn from the grid over the period as a second, much smaller aim: the battery
charges from the output or the grid, with `efficiency` on the way in and on the way out, starting `initial` full and
ending at least as full. Needs JuMP and HiGHS (`using JuMP, HiGHS`). Returns `(; charge, discharge, soc, grid, peak)`,
as [`battery_selfuse`](@ref) does, with `peak` the largest power drawn from the grid.
"""
function battery_peakshave end

"""
    eco2mix(con; days = 14, folder)

The electricity of France every 15 minutes over the last `days` days, from RTE's éCO2mix (its national real-time
data, published on ODRE, Open Data Réseaux Énergies), downloaded once a day into `folder`: the table `grid` (`time`,
in the local time of Paris, the `consumption` and its forecasts of the day before, `forecast_d1`, and of the day,
`forecast_d0`, the production of `nuclear`, `gas`, `coal`, `oil`, `wind`, `solar`, `hydro` and `bioenergy`, `pumping`,
negative while pumping, and `exchanges`, the physical exchanges with neighbouring countries, negative when exporting,
all in MW, and `co2`, the carbon intensity of the electricity produced in France, in g of CO₂ a kWh) on the DuckDB
connection `con`, the times not yet published left out. Returns the number of times.
"""
function eco2mix(con; days::Integer = 14, folder::AbstractString)
	since = today() - Day(days)
	fields = "date_heure, consommation, prevision_j1, prevision_j, nucleaire, gaz, charbon, fioul, eolien, solaire, hydraulique, bioenergies, pompage, ech_physiques, taux_co2"
	url = ODRE * "eco2mix-national-tr/exports/csv?select=" * encoded(fields) * "&where=" * encoded("date_heure >= date'$(since)' AND consommation IS NOT NULL") *
		"&order_by=date_heure&timezone=Europe%2FParis&delimiter=%3B"
	file = cached(url, joinpath(folder, "eco2mix-$(days)-$(today()).csv"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE grid AS
		SELECT CAST(left(CAST(date_heure AS VARCHAR), 19) AS TIMESTAMP) AS time, consommation AS consumption, prevision_j1 AS forecast_d1, prevision_j AS forecast_d0,
			nucleaire AS nuclear, gaz AS gas, charbon AS coal, fioul AS oil, eolien AS wind, solaire AS solar, hydraulique AS hydro, bioenergies AS bioenergy,
			pompage AS pumping, ech_physiques AS exchanges, taux_co2 AS co2
		FROM read_csv('$(quoted(file))', delim = ';', header = true) ORDER BY time""")
	n = scalar(con, "SELECT count(*) FROM grid")
	n == 0 && error("No times of éCO2mix since $(since)")
	return n
end
