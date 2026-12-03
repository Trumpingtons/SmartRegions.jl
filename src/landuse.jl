# Land use and spatial planning: the urban centres of the Global Human Settlement Layer and their growth, its grids of
# built-up surface and population, a cellular automaton of urban growth calibrated on them, the mix of land uses and
# the density of buildings

const GHSL = "https://jeodpp.jrc.ec.europa.eu/ftp/jrc-opendata/GHSL"
const MOLLWEIDE_RADIUS = 6378137.0  # the sphere of ESRI:54009, World Mollweide, on which the GHSL grids lie

const WINDOWS1252 = Dict{UInt8, Char}(0x80 => '€', 0x82 => '‚', 0x83 => 'ƒ', 0x84 => '„', 0x85 => '…', 0x86 => '†', 0x87 => '‡', 0x88 => 'ˆ', 0x89 => '‰',
	0x8a => 'Š', 0x8b => '‹', 0x8c => 'Œ', 0x8e => 'Ž', 0x91 => '‘', 0x92 => '’', 0x93 => '“', 0x94 => '”', 0x95 => '•', 0x96 => '–', 0x97 => '—', 0x98 => '˜',
	0x99 => '™', 0x9a => 'š', 0x9b => '›', 0x9c => 'œ', 0x9e => 'ž', 0x9f => 'Ÿ')

windows1252(bytes) = String([get(WINDOWS1252, b, Char(b)) for b in bytes])  # text in Windows-1252 as UTF-8

"""
    ghsl_centres(con, theme = "GHSL"; folder, table = "centres")

A theme of the GHS Urban Centre Database 2025 (GHS-UCDB R2024A, version 1.2) of the European Commission's Joint
Research Centre, under CC BY 4.0: a row for each of the urban centres of the world, with its id (`ID_UC_G0`), name
(`GC_UCN_MAI_2025`), country (`GC_CNT_GAD_2025`), area, population and region, and the columns of the `theme`, as
`"GHSL"` (built-up surface, volume and population of each epoch from 1975 to 2030), `"SDG"` (the land consumption
rate, population growth rate and their ratio, SDG 11.3.1, of each period), `"LULC"` (land use and land cover) or
another theme of the database. The CSV of the theme is downloaded once into `folder` and written to the table `table`
on the DuckDB connection `con`. Returns the number of rows.
"""
function ghsl_centres(con, theme::AbstractString = "GHSL"; folder::AbstractString, table::AbstractString = "centres")
	name = "GHS_UCDB_THEME_$(uppercase(theme))_GLOBE_R2024A"
	csv = joinpath(mkpath(folder), "$(name).csv")
	if !isfile(csv)
		zip = cached("$(GHSL)/GHS_UCDB_GLOBE_R2024A/GHS_UCDB_THEME_GLOBE_R2024A/$(name)/V1-2/$(name)_V1_2.zip", joinpath(folder, "$(name).zip"))
		bytes = zip_readentry(ZipReader(read(zip)), "$(name).csv")
		write(csv, isvalid(String, bytes) ? bytes : windows1252(bytes))  # some themes are UTF-8, others Windows-1252
		rm(zip)
	end
	DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(csv))', all_varchar = true)")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    mollweide(lon, lat)

The coordinates `(x, y)`, in metres, of the point `lon`, `lat` in degrees in World Mollweide (ESRI:54009), the
projection of the grids of the Global Human Settlement Layer: on a sphere of radius 6,378,137 m, x = 2√2 R λ cos θ / π
and y = √2 R sin θ, with 2θ + sin 2θ = π sin φ, solved for θ by Newton's method.
"""
function mollweide(lon::Real, lat::Real)
	φ, λ = deg2rad(lat), deg2rad(lon)
	θ = φ
	if abs(φ) < π / 2 - 1e-9
		for _ in 1:50
			δ = (2θ + sin(2θ) - π * sin(φ)) / (2 + 2cos(2θ))
			θ -= δ
			abs(δ) < 1e-12 && break
		end
	else
		θ = sign(φ) * π / 2
	end
	return (MOLLWEIDE_RADIUS * 2√2 / π * λ * cos(θ), MOLLWEIDE_RADIUS * √2 * sin(θ))
end

"""
    ghsl_grid(product, year, lon, lat; radius = 15000, folder)

The cells of 100 m of a grid of the Global Human Settlement Layer (R2023A) of the European Commission's Joint Research
Centre, under CC BY 4.0, in a square of `radius` metres each side of the point `lon`, `lat`: `product` `"BUILT_S"`,
the built-up surface of each cell in square metres, or `"POP"`, its residents, for `year`, an epoch from 1975 to 2030
in steps of 5 (those after 2020 projected). The tiles of 1,000 km of the grid that the square crosses are downloaded
once into `folder`; a tile the GHSL does not publish, all sea, and a cell without data read as zero. Returns `(; values, x, y)`: a matrix with
a row for each row of cells from north to south and a column for each column from west to east, and the World
Mollweide coordinates of the centres of its columns and rows. Needs ArchGDAL.jl loaded.
"""
function ghsl_grid end

"""
    neighbour_share(built; radius = 2)

The share of built cells around each cell of the Boolean matrix `built`: of the cells within `radius` cells of it in
each direction (a square of 2 `radius` + 1 cells a side), the cell itself left out, and cells beyond the edges of the
matrix not counted.
"""
function neighbour_share(built::AbstractMatrix{Bool}; radius::Integer = 2)
	m, n = size(built)
	total = zeros(Int, m + 1, n + 1)  # the built cells above and to the left of each corner
	for j in 1:n, i in 1:m
		total[i+1, j+1] = built[i, j] + total[i, j+1] + total[i+1, j] - total[i, j]
	end
	share = zeros(m, n)
	for j in 1:n, i in 1:m
		top, bottom, left, right = max(i - radius, 1), min(i + radius, m), max(j - radius, 1), min(j + radius, n)
		count = total[bottom+1, right+1] - total[top, right+1] - total[bottom+1, left] + total[top, left] - built[i, j]
		share[i, j] = count / ((bottom - top + 1) * (right - left + 1) - 1)
	end
	return share
end

# The predictors of a cell's conversion: a constant, the share of built neighbours and the distance in km from the
# centre of the grid
function growth_predictors(built, radius, cell)
	m, n = size(built)
	share = neighbour_share(built; radius)
	ci, cj = (m + 1) / 2, (n + 1) / 2
	return [(1.0, share[i, j], hypot(i - ci, j - cj) * cell / 1000) for i in 1:m, j in 1:n]
end

"""
    growth_model(before, after; radius = 2, cell = 100)

A logistic regression of the conversion to built-up land of the cells not built in the Boolean matrix `before` and
built in `after`, on the share of their built neighbours within `radius` cells ([`neighbour_share`](@ref)) and their
distance in km from the centre of the grid, of cells of `cell` metres, fitted by maximum likelihood with iteratively
reweighted least squares. Returns `(; coefficients, names, candidates, converted, radius, cell)`: the intercept and
the coefficients of the share and the distance, their names, the cells not built before, and those of them built after.
"""
function growth_model(before::AbstractMatrix{Bool}, after::AbstractMatrix{Bool}; radius::Integer = 2, cell::Real = 100)
	size(before) == size(after) || throw(DimensionMismatch("before and after differ in size"))
	features = growth_predictors(before, radius, cell)
	open = findall(!, before)
	X = [features[k][c] for k in open, c in 1:3]
	y = Float64[after[k] for k in open]
	β = zeros(3)
	for _ in 1:100
		p = 1 ./ (1 .+ exp.(-(X * β)))
		w = p .* (1 .- p)
		step = (X' * (w .* X)) \ (X' * (y .- p))
		β += step
		maximum(abs, step) < 1e-10 && break
	end
	return (; coefficients = β, names = ["intercept", "share of built neighbours", "distance from the centre, km"], candidates = length(open), converted = Int(sum(y)), radius, cell)
end

"""
    grow_built(built, model, cells; steps = 1)

The Boolean matrix `built` grown by `cells` new built cells, allocated by the cellular automaton of `model` (from
[`growth_model`](@ref)): in each of `steps` steps, an equal part of the cells goes to the cells not yet built with the
highest probability of conversion, and the shares of built neighbours are computed again before the next step.
"""
function grow_built(built::AbstractMatrix{Bool}, model, cells::Integer; steps::Integer = 1)
	grown = BitMatrix(built)
	for s in 1:steps
		quota = div(cells * s, steps) - div(cells * (s - 1), steps)
		features = growth_predictors(grown, model.radius, model.cell)
		open = findall(!, grown)
		score = [sum(model.coefficients[c] * features[k][c] for c in 1:3) for k in open]  # the log-odds, in the order of the probabilities
		chosen = open[partialsortperm(score, 1:min(quota, length(open)); rev = true)]
		grown[chosen] .= true
	end
	return grown
end

"""
    figure_of_merit(before, observed, simulated)

The agreement between the change from `before` to `observed` and the change from `before` to `simulated`, three
Boolean maps of built cells, as Pontius and colleagues measure it: hits (cells changed in both), misses (changed only in
the observed), false alarms (changed only in the simulated), and the figure of merit, hits / (hits + misses + false
alarms). Returns `(; figure_of_merit, hits, misses, false_alarms, producers, users)`, with the producer's accuracy,
hits / (hits + misses), and the user's, hits / (hits + false alarms).
"""
function figure_of_merit(before::AbstractMatrix{Bool}, observed::AbstractMatrix{Bool}, simulated::AbstractMatrix{Bool})
	changed, predicted = observed .& .!before, simulated .& .!before
	hits, misses, false_alarms = count(changed .& predicted), count(changed .& .!predicted), count(predicted .& .!changed)
	ratio(a, b) = b == 0 ? NaN : a / b
	return (; figure_of_merit = ratio(hits, hits + misses + false_alarms), hits, misses, false_alarms,
		producers = ratio(hits, hits + misses), users = ratio(hits, hits + false_alarms))
end

"""
    land_use_mix(areas)

The entropy index of land-use mix of the areas of the land uses of a place, as Cervero and Kockelman use it:
−Σ pⱼ ln pⱼ / ln J, with pⱼ the share of land use j and J the number of land uses, from 0 when one use has all the
area to 1 when all have equal areas. A use with no area adds nothing to the sum; NaN when there is no area.
"""
function land_use_mix(areas::AbstractVector{<:Real})
	total = sum(areas)
	(total <= 0 || length(areas) < 2) && return NaN
	return 0.0 - sum(a > 0 ? a / total * log(a / total) : 0.0 for a in areas) / log(length(areas))  # 0.0, not -0.0, for a single use
end

"""
    spacematrix(footprint, floor_area, plan_area)

The measures of density of Berghauser Pont and Haupt's Spacematrix for an area of `plan_area`, with buildings of
`footprint` on the ground and `floor_area` of floors, all in the same unit of area: the floor space index FSI = floor
area / plan area, the ground space index GSI = footprint / plan area, the mean number of storeys L = FSI / GSI, and the
open space ratio OSR = (1 − GSI) / FSI. Returns `(; fsi, gsi, l, osr)`.
"""
function spacematrix(footprint::Real, floor_area::Real, plan_area::Real)
	fsi, gsi = floor_area / plan_area, footprint / plan_area
	return (; fsi, gsi, l = gsi == 0 ? NaN : fsi / gsi, osr = fsi == 0 ? NaN : (1 - gsi) / fsi)
end
