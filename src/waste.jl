# Smart waste and the circular economy: the daily fill levels of smart bins and their collections, the order in which a
# round serves the bins due, and the monthly tonnage of a city's collections

const WYNDHAM_BINS = "https://data.gov.au/data/dataset/660a87c3-480e-498b-bfc3-ec84dc504b1c/resource/58ef5329-3141-4019-be41-24f2584256bc/download/wyndham_smartbin_filllevel.json"
const DSNY_TONNAGE = "https://data.cityofnewyork.us/resource/ebb7-mvp5.csv"

"""
    wyndham_bins(con; folder)

The daily fill levels of the smart bins of Wyndham City Council in Werribee and Point Cook, Victoria, from June 2018
to May 2021, from data.gov.au under CC BY 2.5 AU, downloaded once into `folder`: the table `bins` on the DuckDB
connection `con` (`bin`, the serial number, `site`, the place of the bin, `stream`, general or recycling, from its
description, `description`, `lon`, `lat`, `day`, `fullness`, from 0 to 10 as the data give it, `threshold`, the
fullness at which the bin is reported full, and `reason`, as the data give it: NOT_READY, FULLNESS or ALERT), a row for
each bin and day, the fullest when a day has several. Returns the number of rows.
"""
function wyndham_bins(con; folder::AbstractString)
	file = cached(WYNDHAM_BINS, joinpath(mkpath(folder), "wyndham-smartbin-filllevel.json"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE bins AS
		WITH r AS (SELECT CAST(x->>'\$.properties.serialNumber' AS BIGINT) AS bin, x->>'\$.properties.description' AS description,
			CAST(x->>'\$.geometry.coordinates[0]' AS DOUBLE) AS lon, CAST(x->>'\$.geometry.coordinates[1]' AS DOUBLE) AS lat,
			CAST(x->>'\$.properties.timestamp' AS DATE) AS day, CAST(x->>'\$.properties.latestFullness' AS INTEGER) AS fullness,
			CAST(x->>'\$.properties.fullnessThreshold' AS INTEGER) AS threshold, x->>'\$.properties.reason' AS reason
			FROM $(jsonrows([file], "\$.features")))
		SELECT bin, trim(regexp_replace(regexp_replace(description, ' - General Waste\$', ''), ' [GR] ', ' ')) AS site,
			CASE WHEN regexp_matches(description, ' R ') THEN 'recycling' ELSE 'general' END AS stream, description, lon, lat, day,
			max(fullness) AS fullness, any_value(threshold) AS threshold, arg_max(reason, fullness) AS reason
		FROM r GROUP BY bin, description, lon, lat, day ORDER BY bin, day""")
	return scalar(con, "SELECT count(*) FROM bins")
end

"""
    bin_cycles(day, fullness; threshold)

The collections of a bin from its readings of `fullness` on the dates `day`: a collection is taken to fall between two
consecutive readings when the fullness falls. Returns `(; collections, before, days_between, days_full, share_full,
rate)`: the date of the first reading after each collection, the fullness of the last reading before it, the mean
days between collections, the readings at or above `threshold` and their share of the readings, and the mean rise of
the fullness a day between consecutive readings without a collection.
"""
function bin_cycles(day, fullness; threshold::Real)
	order = sortperm(collect(day))
	d, f = collect(day)[order], Float64.(collect(fullness)[order])
	emptied = [k for k in 2:length(f) if f[k] < f[k-1]]
	steady = [k for k in 2:length(f) if f[k] >= f[k-1]]
	span = sum(k -> Dates.value(d[k] - d[k-1]), steady; init = 0)
	return (; collections = d[emptied], before = f[emptied .- 1],
		days_between = length(emptied) > 1 ? Dates.value(d[emptied[end]] - d[emptied[1]]) / (length(emptied) - 1) : NaN,
		days_full = count(>=(threshold), f), share_full = count(>=(threshold), f) / length(f),
		rate = span == 0 ? NaN : sum(k -> f[k] - f[k-1], steady; init = 0.0) / span)
end

"""
    collection_tour(minutes; start = 1, closed = true)

The order in which a round visits the stops of a matrix of travel `minutes` between them (a row for each stop of
departure, as [`travel_matrix`](@ref) gives it), starting at the stop `start`: built by the nearest-neighbour rule,
from each stop to the nearest stop not yet visited, then improved by 2-opt, reversing a stretch of the round whenever
that shortens it, until no reversal does; with `closed`, the round returns to its start. Returns `(; order, minutes)`.
"""
function collection_tour(minutes::AbstractMatrix; start::Integer = 1, closed::Bool = true)
	n = size(minutes, 1)
	n <= 1 && return (; order = collect(1:n), minutes = 0.0)
	cost(t) = sum(minutes[t[k], t[k+1]] for k in 1:length(t)-1) + (closed ? minutes[t[end], t[1]] : 0.0)
	tour, left = [start], setdiff(1:n, start)
	while !isempty(left)
		k = argmin(j -> minutes[tour[end], j], left)
		push!(tour, k)
		deleteat!(left, findfirst(==(k), left))
	end
	best, improved = cost(tour), true
	while improved
		improved = false
		for i in 2:n-1, j in i+1:n
			candidate = [tour[1:i-1]; reverse(tour[i:j]); tour[j+1:end]]  # the costs of the reversed stretch are recomputed, so that one-way streets count
			c = cost(candidate)
			if c < best - 1e-9
				tour, best, improved = candidate, c, true
			end
		end
	end
	isfinite(best) || error("Some stops cannot be reached from others on the network")
	return (; order = tour, minutes = best)
end

"""
    dsny_tonnage(con; folder)

The tonnage that New York City's Department of Sanitation collects each month from residences and institutions in
each community district, since 1990, from NYC Open Data, downloaded once a day into `folder`: the table `tonnage` on
the DuckDB connection `con` (`month`, the first day of the month, `borough`, `district`, the borough and the number of
the community district, and the tons of `refuse`, `paper`, `mgp`, metal, glass and plastic, `organics`, the
residential organics, `school_organics`, `leaves`, `trees`, Christmas trees, and `other_organics`). Returns the
number of rows.
"""
function dsny_tonnage(con; folder::AbstractString)
	mkpath(folder)
	name = "dsny-tonnage-$(today()).csv"
	foreach(f -> startswith(f, "dsny-tonnage-") && f != name && rm(joinpath(folder, f)), readdir(folder))
	file = cached("$(DSNY_TONNAGE)?\$limit=200000", joinpath(folder, name))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE tonnage AS
		SELECT CAST(strptime(month, '%Y / %m') AS DATE) AS month, borough, borough || ' ' || communitydistrict AS district,
			TRY_CAST(refusetonscollected AS DOUBLE) AS refuse, TRY_CAST(papertonscollected AS DOUBLE) AS paper, TRY_CAST(mgptonscollected AS DOUBLE) AS mgp,
			TRY_CAST(resorganicstons AS DOUBLE) AS organics, TRY_CAST(schoolorganictons AS DOUBLE) AS school_organics, TRY_CAST(leavesorganictons AS DOUBLE) AS leaves,
			TRY_CAST(xmastreetons AS DOUBLE) AS trees, TRY_CAST(otherorganicstons AS DOUBLE) AS other_organics
		FROM read_csv('$(quoted(file))', all_varchar = true) ORDER BY month, district""")
	return scalar(con, "SELECT count(*) FROM tonnage")
end
