# Access to public services and citizen engagement: the open data of cities through the Socrata Open Data API (the
# service requests of New York City's 311, Chicago's building permits, Cambridge's participatory budgeting), the census
# tracts and the American Community Survey of the United States Census Bureau, tickets split among crews, a
# participatory budget allocated by its votes, and the concentration index of a service by income

const NYC_311 = "https://data.cityofnewyork.us/resource/erm2-nwe9"
const CHICAGO_PERMITS = "https://data.cityofchicago.org/resource/ydr8-5enu"
const CAMBRIDGE_PB = "https://data.cambridgema.gov/resource/uhwd-9y6q"
const TIGERWEB = "https://tigerweb.geo.census.gov/arcgis/rest/services/TIGERweb"
const ACS_FILES = "https://www2.census.gov/programs-surveys/acs/summary_file"

"""
    socrata(con, resource; select = "*", where = nothing, order = ":id", limit = nothing, table)

The rows of a dataset of a Socrata open data portal that meet `where`, a SoQL condition, written to the table `table`
on the DuckDB connection `con` with every column as text: `resource` is the dataset's address,
`https://<portal>/resource/<id>`, `select` the SoQL columns, `order` the order in which the rows are read, in pages of
50,000, and `limit` the most rows read (all when `nothing`). With `group`, SoQL columns to group by, the portal counts
or sums the rows itself (`select = "agency, count(*) AS n"`), and its answer, of up to `limit` or 50,000 rows, is the
table. Errors when no row meets `where`. Returns the number of rows.
"""
function socrata(con, resource::AbstractString; select::AbstractString = "*", where = nothing, group = nothing, order::AbstractString = ":id", limit = nothing, table::AbstractString)
	soql(params) = "$(resource).csv?" * join(["$(k)=$(encoded(v))" for (k, v) in params], "&")
	condition = where === nothing ? [] : ["\$where" => where]
	if group !== nothing
		file = tempname() * ".csv"
		cached(soql(["\$select" => select; condition; "\$group" => group; "\$order" => order == ":id" ? group : order; "\$limit" => string(something(limit, 50_000))]), file)
		DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(file))', all_varchar = true, header = true)")
		rm(file)
		n = scalar(con, "SELECT count(*) FROM $(table)")
		n == 0 && error("No row of $(resource) meets $(something(where, "the query"))")
		return n
	end
	counted = tempname() * ".csv"
	cached(soql(["\$select" => "count(*) AS n"; condition]), counted)
	total = parse(Int, strip(split(read(counted, String), '\n')[2], '"'))
	rm(counted)
	total = limit === nothing ? total : min(total, limit)
	total == 0 && error("No row of $(resource) meets $(something(where, "the query"))")
	page = 50_000
	for offset in 0:page:total-1
		file = tempname() * ".csv"
		cached(soql(["\$select" => select; condition; "\$order" => order; "\$limit" => string(min(page, total - offset)); "\$offset" => string(offset)]), file)
		rows = "SELECT * FROM read_csv('$(quoted(file))', all_varchar = true, header = true)"
		DBInterface.execute(con, offset == 0 ? "CREATE OR REPLACE TABLE $(table) AS $(rows)" : "INSERT INTO $(table) BY NAME $(rows)")
		rm(file)
	end
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    nyc_requests(con, from, to; where = "true", table = "requests")

The service requests made to New York City's 311 from the day `from` to the day `to`, both included, that meet
`where`, a SoQL condition over the columns of the dataset (as `"descriptor = 'Pothole'"`), from NYC Open Data, written
to the table `table`: `id`, `created`, `closed` (timestamps), `agency` (the agency the request was routed to),
`complaint`, `descriptor`, `status`, `borough`, `board` (the community board), `channel` (phone, online, mobile or
other), `lat`, `lon` and `resolution`. Returns the number of requests.
"""
function nyc_requests(con, from::Date, to::Date; where::AbstractString = "true", table::AbstractString = "requests")
	raw = "$(table)_raw"
	socrata(con, NYC_311; select = "unique_key, created_date, closed_date, agency, complaint_type, descriptor, status, borough, community_board, open_data_channel_type, latitude, longitude, resolution_description",
		where = "created_date >= '$(from)T00:00:00' AND created_date < '$(to + Day(1))T00:00:00' AND ($(where))", table = raw)
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT unique_key AS id, CAST(created_date AS TIMESTAMP) AS created, TRY_CAST(closed_date AS TIMESTAMP) AS closed,
		agency, complaint_type AS complaint, descriptor, status, borough, community_board AS board, lower(open_data_channel_type) AS channel,
		TRY_CAST(latitude AS DOUBLE) AS lat, TRY_CAST(longitude AS DOUBLE) AS lon, resolution_description AS resolution FROM $(raw) ORDER BY created""")
	DBInterface.execute(con, "DROP TABLE $(raw)")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    chicago_permits(con, from, to; where = "true", table = "permits")

The building permits that the City of Chicago issued from the day `from` to the day `to`, both included, that meet
`where`, a SoQL condition, from the Chicago Data Portal, written to the table `table`: `id`, `permit`, `permit_type`,
`review_type`, `work_type`, `applied` and `issued` (dates), `days` (the processing time the portal gives), `fee`
(the total fee, in dollars), `cost` (the reported cost of the work), `community_area`, `lat` and `lon`. The names
of the contacts are not read. Returns the number of permits.
"""
function chicago_permits(con, from::Date, to::Date; where::AbstractString = "true", table::AbstractString = "permits")
	raw = "$(table)_raw"
	socrata(con, CHICAGO_PERMITS; select = "id, permit_, permit_type, review_type, work_type, application_start_date, issue_date, processing_time, total_fee, reported_cost, community_area, latitude, longitude",
		where = "issue_date >= '$(from)T00:00:00' AND issue_date < '$(to + Day(1))T00:00:00' AND ($(where))", table = raw)
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT id, permit_ AS permit, permit_type, review_type, work_type,
		CAST(TRY_CAST(application_start_date AS TIMESTAMP) AS DATE) AS applied, CAST(TRY_CAST(issue_date AS TIMESTAMP) AS DATE) AS issued, TRY_CAST(processing_time AS INTEGER) AS days,
		TRY_CAST(total_fee AS DOUBLE) AS fee, TRY_CAST(reported_cost AS DOUBLE) AS cost, TRY_CAST(community_area AS INTEGER) AS community_area,
		TRY_CAST(latitude AS DOUBLE) AS lat, TRY_CAST(longitude AS DOUBLE) AS lon FROM $(raw) ORDER BY issued""")
	DBInterface.execute(con, "DROP TABLE $(raw)")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    cambridge_budgeting(con; table = "projects")

The projects on the final ballots of the participatory budgeting of the City of Cambridge, Massachusetts, from its
first cycle in 2014–2015, from the City's open data portal, written to the table `table`: `cycle`, `dates`,
`project`, `votes`, `cost` (in dollars), `winner` (a Boolean), `budget_year` and `location`. Returns the number of
projects.
"""
function cambridge_budgeting(con; table::AbstractString = "projects")
	raw = "$(table)_raw"
	socrata(con, CAMBRIDGE_PB; select = "pb_cycle, date_range, project, total_votes, project_cost, winning_project, capital_budget, location_description", table = raw)
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT CAST(pb_cycle AS INTEGER) AS cycle, trim(date_range, ' ()') AS dates, project, TRY_CAST(total_votes AS INTEGER) AS votes,
		TRY_CAST(project_cost AS DOUBLE) AS cost, lower(winning_project) = 'yes' AS winner, capital_budget AS budget_year, location_description AS location FROM $(raw) ORDER BY cycle, votes DESC""")
	DBInterface.execute(con, "DROP TABLE $(raw)")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    us_tracts(con, county, state; table = "tracts")

The census tracts of a county of the United States, `county` as the Census Bureau names it (`"Philadelphia County"`,
`"Suffolk County"`) and `state` by its postal code or name (`"PA"`, `"Pennsylvania"`), from the TIGERweb services of
the Census Bureau, written to the table `table`: `geoid` (the 11 digits of the tract), `name`, `land_m2`, `lon` and
`lat` (the tract's internal point) and `geom`. Needs DuckDB's spatial extension. Returns the number of tracts.
"""
function us_tracts(con, county::AbstractString, state::AbstractString; table::AbstractString = "tracts")
	arcgis(layer, where, fields; geometry = false) = "$(TIGERWEB)/$(layer)/query?where=$(encoded(where))&outFields=$(fields)&returnGeometry=$(geometry)&f=$(geometry ? "geojson" : "json")"
	answer(url) = (file = tempname(); cached(url, file); text = read(file, String); rm(file); text)
	s = quoted(state)
	m = match(r"\"STATE\"\s*:\s*\"(?<fips>\d{2})\"", answer(arcgis("State_County/MapServer/0", "STUSAB = '$(uppercase(s))' OR UPPER(NAME) = '$(uppercase(s))'", "STATE")))
	m === nothing && error("No state $(state) in TIGERweb: give its postal code, as \"PA\", or its name")
	c = match(r"\"COUNTY\"\s*:\s*\"(?<fips>\d{3})\"", answer(arcgis("State_County/MapServer/1", "STATE = '$(m[:fips])' AND UPPER(NAME) = '$(uppercase(quoted(county)))'", "COUNTY")))
	c === nothing && error("No county $(county) in $(state) in TIGERweb: give its name as the Census Bureau writes it, as \"Philadelphia County\"")
	file = tempname() * ".geojson"
	cached(arcgis("Tracts_Blocks/MapServer/0", "STATE = '$(m[:fips])' AND COUNTY = '$(c[:fips])'", "GEOID,NAME,AREALAND,INTPTLAT,INTPTLON"; geometry = true), file)
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT GEOID AS geoid, NAME AS name, CAST(AREALAND AS DOUBLE) AS land_m2,
		CAST(INTPTLON AS DOUBLE) AS lon, CAST(INTPTLAT AS DOUBLE) AS lat, geom FROM ST_Read('$(quoted(file))') ORDER BY geoid""")
	rm(file)
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    acs_table(con, code; year = 2024, folder, table = lowercase(code))

A table of the 5-year estimates of the American Community Survey of the United States Census Bureau, `code` as
`"B19013"` (median household income) or `"B01003"` (total population), for every geography of the country, from the
Census Bureau's table-based summary files, which need no key: the file of the table and `year` (the last year of the
five) is downloaded once into `folder` and written to the table `table`, with `GEO_ID` (a tract's is `1400000US`
and its 11 digits) and the estimate (`_E`) and margin of error (`_M`) of each line of the table. Returns the number of rows.
"""
function acs_table(con, code::AbstractString; year::Integer = 2024, folder::AbstractString, table::AbstractString = lowercase(code))
	name = "acsdt5y$(year)-$(lowercase(code)).dat"
	file = cached("$(ACS_FILES)/$(year)/table-based-SF/data/5YRData/$(name)", joinpath(mkpath(folder), name))
	DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(file))', delim = '|', header = true, types = {'GEO_ID': 'VARCHAR'})")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    crew_split(lon, lat, crews)

The tickets at the points `lon`, `lat` (in degrees) split among `crews` crews, by k-means: the first centres are the
point farthest from the mean point and then, one by one, the point farthest from the centres chosen; each point then
goes to its nearest centre and each centre moves to the mean of its points, until no point changes crew. Distances are
taken on a plane tangent at the mean latitude. Returns the crew of each point, from 1 to `crews`.
"""
function crew_split(lon::AbstractVector{<:Real}, lat::AbstractVector{<:Real}, crews::Integer)
	n = length(lon)
	(1 <= crews <= n && length(lat) == n) || throw(ArgumentError("crews must be from 1 to the number of points"))
	x, y = lon .* cosd(sum(lat) / n), Float64.(lat)
	distance(i, cx, cy) = hypot(x[i] - cx, y[i] - cy)
	first_centre = argmax([distance(i, sum(x) / n, sum(y) / n) for i in 1:n])
	chosen = [first_centre]
	while length(chosen) < crews
		push!(chosen, argmax([minimum(distance(i, x[c], y[c]) for c in chosen) for i in 1:n]))
	end
	cx, cy = x[chosen], y[chosen]
	crew = zeros(Int, n)
	for _ in 1:100
		nearest = [argmin([distance(i, cx[k], cy[k]) for k in 1:crews]) for i in 1:n]
		nearest == crew && break
		crew = nearest
		for k in 1:crews
			members = findall(==(k), crew)
			isempty(members) || (cx[k] = sum(x[members]) / length(members); cy[k] = sum(y[members]) / length(members))
		end
	end
	return crew
end

"""
    budget_allocation(votes, costs, budget; rule = :greedy)

The projects funded from `budget` by the votes they received and their `costs`: with `rule = :greedy`, the projects
in order of their votes (the cheaper first between equal votes), each funded if it fits in what is left of the budget;
with `rule = :utilitarian`, the projects whose votes add up to the most among those whose costs fit in the budget, by
dynamic programming over the costs in units of their greatest common divisor (costs and budget whole numbers). Returns
the indices of the projects funded, in order of their votes.
"""
function budget_allocation(votes::AbstractVector{<:Real}, costs::AbstractVector{<:Real}, budget::Real; rule::Symbol = :greedy)
	length(votes) == length(costs) || throw(DimensionMismatch("votes and costs differ in length"))
	order = sortperm(collect(zip(-votes, costs)))
	if rule == :greedy
		left, funded = budget, Int[]
		for k in order
			costs[k] <= left && (push!(funded, k); left -= costs[k])
		end
		return funded
	end
	rule == :utilitarian || throw(ArgumentError("rule is :greedy or :utilitarian"))
	all(isinteger, costs) && isinteger(budget) || throw(ArgumentError("the utilitarian rule needs whole costs and budget"))
	unit = gcd(Int.(costs)..., Int(budget))
	w, capacity = Int.(costs) .÷ unit, Int(budget) ÷ unit
	best = zeros(length(votes) + 1, capacity + 1)  # the most votes of the first k projects within c units
	for k in eachindex(votes), c in 0:capacity
		best[k+1, c+1] = max(best[k, c+1], w[k] <= c ? best[k, c-w[k]+1] + votes[k] : -Inf)
	end
	funded, c = Int[], capacity
	for k in reverse(eachindex(votes))
		best[k+1, c+1] != best[k, c+1] && (push!(funded, k); c -= w[k])
	end
	return sort(funded; by = k -> findfirst(==(k), order))
end

"""
    concentration_index(outcome, income; weights = ones(length(outcome)))

The concentration index of `outcome` (a distance to a service, a share of people served) by `income`, as Kakwani,
Wagstaff and van Doorslaer compute it: twice the weighted covariance of the outcome and the fractional rank of income,
over the weighted mean of the outcome, the rank of each unit being the share of the `weights` (as population) below it
plus half its own. From −1 to 1: positive when the outcome is concentrated among the higher incomes, negative among
the lower, 0 when it is spread evenly.
"""
function concentration_index(outcome::AbstractVector{<:Real}, income::AbstractVector{<:Real}; weights::AbstractVector{<:Real} = ones(length(outcome)))
	length(outcome) == length(income) == length(weights) || throw(DimensionMismatch("outcome, income and weights differ in length"))
	order = sortperm(income)
	h, w = Float64.(outcome[order]), Float64.(weights[order]) ./ sum(weights)
	rank = cumsum(w) .- w ./ 2
	μ, r̄ = sum(w .* h), sum(w .* rank)
	return 2 * sum(w .* (h .- μ) .* (rank .- r̄)) / μ
end
