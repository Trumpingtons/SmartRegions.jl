# SmartRegions.jl

Open data of places for smart cities and regions, read into DuckDB from Julia.

- **Overture Maps**: the buildings, places, roads, boundaries and addresses of an area, read over HTTPS from the GeoParquet files of the newest release, only the parts that overlap the area.
- **The OpenSky Network**: the aircraft over an area now, the track of an aircraft, and the arrivals and departures of an airport on a day, from its REST API, anonymous or with an API client.
- **Mapillary**: the street-level images of an area from its coverage tiles or its image search, its map features (traffic signs and other objects detected in the images), the images near a point, and thumbnails.
- **The Copernicus Data Space Ecosystem**: the scenes of a collection (Sentinel-1, -2, -3, -5P and others) over an area from its STAC catalogue, and the files of their bands.
- **USGS EarthExplorer**: the scenes of a dataset (Landsat and others) over an area, the bands of a Landsat scene, and the SRTM tiles of an area, from its Machine-to-Machine API.
- **OpenTopography**: the topographic datasets over an area from its catalogue, and the elevation of an area from a global model or from USGS 3DEP.
- **OpenStreetMap**: the features with a tag over an area from the Overpass API, now or as of a date, and the layers or the full extract of a region from Geofabrik, now or on 1 January of an earlier year.
- **Street networks**: the streets of OpenStreetMap over an area as a directed graph of Graphs.jl for walking, cycling or driving, with the fastest routes, travel times, service areas and matrices of travel times on it.
- **Eurostat**: the NUTS regions, local administrative units, countries and Urban Audit cities of GISCO, and the tables of Eurostat's API.
- **INSPIRE**: the datasets of data.europa.eu and their download services, and the features of a Web Feature Service, an Atom feed or an OGC API Features.
- **Mobility**: the commuters between the zones of a city from its census or employment statistics, trips by bike, taxi and bus, counts of road traffic, and the flights of a month from the OpenSky Network's flight list.
- **Urban mobility**: the hourly flow and occupancy of the road sections of the permanent counters of Paris, their fundamental diagram, the approaches of a junction with their lanes from OpenStreetMap and its fixed-time timings by Webster's method, the service of each route of a GTFS timetable (trips, peak headway, trip times, vehicles), and the stations of a bike-sharing system now from its GBFS feed.
- **Smart buildings and energy grids**: the hourly meters of the 1,636 buildings of the Building Data Genome 2 and the weather of their sites, Price's parameters of the shape of a building's daily load, a time-of-week-and-temperature baseline with its NMBE and CV(RMSE), the daily and seasonal variations of the heat load of a network, the hourly output of a photovoltaic system from PVGIS, a battery run by self-consumption or by linear programming to shave the peak drawn from the grid (with JuMP and HiGHS loaded), and the consumption, production mix and carbon intensity of France from RTE's éCO2mix.
- **Urban climate and environmental resilience**: the hourly NO2, PM10, PM2.5 and O3 of the sampling points of a European city from the European Environment Agency, the results of the sanitary checks of the drinking water of a French commune from Hub'Eau, the river levels now and the flood alerts and warnings around a place in England, the flow and rainfall of the Environment Agency's gauges, the storms of a rainfall series, their quickflow by Hewlett and Hibbert's line, curve numbers by Hawkins's method and runoff by the Soil Conservation Service's equation, the baseflow index by the filter of Lyne and Hollick and the Richards-Baker flashiness index, and the hourly observations of Météo-France's weather stations by department.
- **Smart waste and the circular economy**: the daily fill levels of the smart bins of Wyndham City Council from 2018 to 2021, the collections they reveal, the days between them and the rise of the fill, a collection round through the bins due by the nearest-neighbour rule and 2-opt on a matrix of travel times, and the monthly tonnage of refuse, paper, metal, glass and plastic, and organics that New York City's Department of Sanitation collects in each community district.
- **Land use and spatial planning**: the urban centres of the GHS Urban Centre Database 2025, with their built-up surface, volume and population from 1975 to 2030 and their land use efficiency (SDG 11.3.1); the 100 m grids of built-up surface and population of the Global Human Settlement Layer around a point (with ArchGDAL.jl); a cellular automaton of urban growth calibrated by logistic regression and checked by the figure of merit; the entropy index of land-use mix; and the Spacematrix measures of density.
- **Access to public services and citizen engagement**: the datasets of Socrata's open data portals through SoQL, New York City's 311 service requests, Chicago's building permits and Cambridge's participatory budgeting ballots; tickets split among crews by k-means; a budget allocated by the greedy or utilitarian rule; the census tracts of a county from TIGERweb and the tables of the American Community Survey from its summary files, without a key; and the concentration index of a service by income.
- **Precision agriculture**: the parcels of France's Registre parcellaire graphique from IGN's Géoplateforme, year by year, with their crops and groups of crops; the crop sequences at the points of a grid, the transitions between crops and the changes, repeats and number of crops of a sequence; the Sentinel-2 Level-2A scenes of Earth Search over a field and the reflectance of its cells of 10 m, read from the window of the field only (with ArchGDAL.jl); management zones by fuzzy c-means with the partition coefficient and entropy; the daily weather of NASA POWER or of ERA5 (through Open-Meteo's Historical Weather API) and growing degree-days by McMaster and Wilhelm's two methods; and SoilGrids 2.0 at six depths, with the USDA texture class.
- **Water resources and irrigation**: the reference evapotranspiration of a day by FAO-56's Penman-Monteith equation, the crop coefficient of each day of a season and the daily water balance of the root zone, with or without irrigation; the water held by a soil at field capacity and the wilting point by Saxton and Rawls's equations; the Standardised Precipitation Index of 1 to 12 months; the wells of France's network of groundwater levels and their daily levels, the river gauges of France and their daily flows, and the yearly volumes of France's register of water withdrawals, from Hub'Eau; the Mann-Kendall test and Sen's slope; and the VCN3, VCN10 and QMNA of each year, the QMNA5 and the flow-duration curve.
- **Rural accessibility and connectivity**: the residents of the GHSL's 100 m grid within a square on the ground, wherever it lies, the urban clusters of the Degree of Urbanisation, and the residents within a distance of what is nearest; points along OpenStreetMap's all-season roads, for the Rural Access Index, and its services from the Overpass API; the travel time from every node of a street network to the nearest service; the departures and routes of each stop of a GTFS timetable on a day; France's premises eligible to each download rate and technology of fixed broadband, by commune and quarter since 2020, and its mobile sites with their technologies and programmes, from Arcep; and the fixed and mobile tiles of Ookla's Speedtest open data, by quadkey, each quarter since 2019.
- **Land cover change**: the window of a square from Impact Observatory's annual maps of 10 m (2017 to 2023), ESA WorldCover (2020 and 2021) and Hansen's Global Forest Change (canopy cover of 2000, year of loss to 2024, gain to 2012), read from their Cloud-Optimised GeoTIFFs onto a grid of the place's UTM zone; CORINE Land Cover and its changes from 1990 to 2018 from the European Environment Agency's map services; the median NDVI of each cell over the clear days of a season of Sentinel-2; the cross-tabulation of two maps, with the gain, loss, net change and swap of each class (Pontius, Shusas and McEachern) and the agreement and the quantity and allocation disagreement (Pontius and Millones); the patches of a class by eight neighbours, with landscape metrics and Jaeger's effective mesh size; and the cells of a grid as GeoJSON squares to draw on a map.
- **Renewable energy siting**: the hourly output of 1 kWp from PVGIS, fixed at its best slope, on a single-axis tracker or on a two-axis tracker; ERA5's hourly wind at 10 m and 100 m from Open-Meteo; the Weibull distribution of wind speed by maximum likelihood (Seguro and Lambert) or by moments (Justus et al.), and the wind power density; the power curves of NREL's turbine models and a turbine's output at each speed; the winds by sector of direction; the Copernicus DEM GLO-30 on a grid of the place's UTM zone, and the cells of such a grid under the geometries of a query; the exact Euclidean distance from each cell to the nearest marked cell (Felzenszwalb and Huttenlocher); and OpenStreetMap's power lines, substations, plants and generators, with their voltages, output and areas, and its protected areas.
- **Natural hazards**: MODIS's monthly burned area (MCD64A1) on a grid of the place's UTM zone, from the Planetary Computer, and the differenced Normalized Burn Ratio of Sentinel-2 (Key and Benson); GloFAS's daily river discharge from Open-Meteo's Flood API; annual maxima, L-moments, the Gumbel and generalized extreme-value distributions by L-moments (Hosking, Wallis and Wood), return levels and periods, and Gringorten's plotting positions; the events of the FDSN services of INGV, USGS and the EMSC; the magnitude of completeness by maximum curvature, the b-value by maximum likelihood with Shi and Bolt's standard error, and the modified Omori law by maximum likelihood (Ogata); the percentiles of each day of the calendar, warm and cold spells and indices of extreme temperature of the ETCCDI; IBTrACS's best tracks, the storms that passed near a place and their Saffir-Simpson categories; NASA's Global Landslide Catalog, ERA5's daily weather before each event, rainfall events and thresholds (Brunetti et al.), and frequency ratios.
- **Google's maps**: pages with Google's 2D maps (roadmap, satellite, terrain) or its photorealistic 3D map, with features of one's own drawn on them, coloured by a column: polygons raised to a height, lines at their altitudes, points with labels.
- **Places**: the box around a point, the UTM zone of a point, a box in another coordinate system, GeoJSON written from a query, and the features of a vector file in longitude and latitude.
- **Terrain models for archaeological prospection**: relief visualisation as RVT 2.2.3 computes it (the local relief model, the sky-view factor, positive and negative openness, shaded relief, slope and the layered image), candidate features (mounds and pits from their depressions, mounds, pits and ring ditches by template matching, and regions of local relief by threshold and shape), the scheduled monuments of the National Heritage List for England within an area, and maps of the rasters side by side with Esri's World Imagery of the same ground, which drag and zoom together.

The functions that read data take a DuckDB connection with the extensions `spatial` and, for files over HTTPS, `httpfs` loaded. Overture Maps, Mapillary and the catalogues of satellite scenes and topographic datasets are read into tables; the OpenSky functions return the SQL that reads what they downloaded, to make a table of or join with others. The files of bands and elevation models are downloaded once into a folder and returned as paths, to read with Rasters.jl, and so are the files of OpenStreetMap, GISCO and the sources of mobility, which a later call reads from there. The map functions write an HTML page and return its path; the page holds the key, so it is written to a temporary folder that Julia removes when it exits. The terrain functions take a matrix of heights and its cell size, or a `Raster` of Rasters.jl, whose grid their results keep.

## Usage

```julia
using SmartRegions, DuckDB, Tables

con = DBInterface.connect(DuckDB.DB)
foreach(sql -> DBInterface.execute(con, sql), ["LOAD spatial", "LOAD httpfs", "SET geometry_always_xy = true"])

# The buildings of Overture Maps within 300 m of Martin Place, Sydney, with their heights
r = overture(con, "building"; within = (151.2093, -33.8675, 300), columns = "id, names.primary AS name, height, num_floors", table = "buildings")
println(r.n, " buildings from Overture release ", r.release)

# Drawn on Google's 3D map, raised to their heights and coloured by them (a key of the Google Maps Platform)
ENV["GOOGLE_MAPS_API_KEY"] = "your key"
buildings = geojson(con, "SELECT name, height, geom FROM buildings WHERE height > 0")
page = googlemap3d("Sydney CBD, Buildings by Height", 151.2093, -33.8675; features = buildings, height = "height", column = "height")
# open page in a web browser; in Pollis, Pollis.browse(page)

# Google's satellite map of the harbour
googlemap("Sydney Harbour, Satellite", 151.2125, -33.858; types = "satellite", zoom = 16)

# The aircraft over a box of 60 km around the harbour now, from the OpenSky Network, and the track of the first one
DBInterface.execute(con, "CREATE OR REPLACE TABLE aircraft AS " * opensky_states(around(151.2125, -33.858, 30_000)))
first_aircraft = only(Tables.columntable(DBInterface.execute(con, "SELECT icao24 FROM aircraft WHERE NOT on_ground LIMIT 1")).icao24)
track = opensky_track(first_aircraft)
track === nothing || DBInterface.execute(con, "CREATE OR REPLACE TABLE track AS " * track)
opensky_credits()  # the credits left today

# The Sentinel-2 scenes over central Bologna in June 2025 with at most 10% of clouds, from the catalogue, which needs no account
box = (11.30, 44.47, 11.37, 44.52)
copernicus_scenes(con, "sentinel-2-l2a"; box, days = ("2025-06-01", "2025-06-30"), cloud = 10)
scene = only(Tables.columntable(DBInterface.execute(con, "SELECT id FROM scenes ORDER BY covered DESC, cloud LIMIT 1")).id)
red = copernicus_band(con, scene, "B04_10m"; folder = "copernicus")  # the red band, with an account
x0, y0, x1, y1 = projected_box(con, box, red.crs)  # the box in the band's UTM zone, to crop it with Rasters.jl

# The elevation of the same box from Copernicus GLO-30, by OpenTopography
dem = opentopography_dem(box, "COP30"; folder = "opentopography")

# The Mapillary images within 100 m of the Piazza Maggiore, with their distance from it
mapillary_near(con, 11.3426, 44.4938, 100)

# The schools of OpenStreetMap in the same box, from the Overpass API
schools = osm_overpass(box, "amenity=school")
osm_read(con, schools.file, "amenity=school"; folder = "osm", table = "schools")

# The fastest walk from Cambridge station to King's College Chapel, on the streets of OpenStreetMap
osm_streets(con, (0.105, 52.188, 0.145, 52.216); folder = "streets")
net = street_network(con, "walk")
from, _ = nearest_node(con, net, 0.13772, 52.19411)
to, _ = nearest_node(con, net, 0.11654, 52.20478)
path, minutes, km = fastest_route(net, from, to)

# The NUTS 3 regions of Italy from GISCO, and their population density from Eurostat
nuts = gisco_file("nuts", "NUTS_RG_20M_2024_4326_LEVL_3"; folder = "gisco")
DBInterface.execute(con, "CREATE TABLE regions AS SELECT * FROM $(vector_units(con, nuts)) WHERE CNTR_CODE = 'IT'")
eurostat(con, "demo_r_d3dens", "A.PER_KM2.")

# The commuters between the municipalities around Amsterdam, from Statistics Netherlands
commuting_flows(con, "amsterdam"; folder = "mobility")

# The fundamental diagram of a road section of Paris, from 90 days of its hourly counts
road_sections(con; folder = "urban")
road_hours(con, ["5439"]; days = 90, folder = "urban")
h = Tables.columntable(DBInterface.execute(con, "SELECT occupancy, flow FROM hours"))
fundamental_diagram(h.occupancy, h.flow)

# A lidar terrain model of one's own: its local relief model, the mounds in it, and the scheduled monuments of England
# within it
using Rasters, ArchGDAL
dem = replace_missing(read(Raster("dtm.tif")), NaN32)
lrm = local_relief(dem; radius = 20)
mounds = find_mounds(dem).candidates
scheduled_monuments(con, dem)

# The local relief beside imagery of the same ground, on a page whose maps move together
page = terrain_maps("Local Relief", "Local Relief" => (lrm, -0.5, 0.5))
```

## Keys and Accounts

Google's maps need a key of the Google Maps Platform, as `ENV["GOOGLE_MAPS_API_KEY"]` or the keyword `key`; a Maps Demo Key, without billing, covers the 2D and 3D maps. The OpenSky Network answers anonymous requests for the aircraft now and live tracks; the flights of an airport and past tracks need an API client, created on the Account page of an OpenSky Network account, as `ENV["OPENSKY_CLIENT_ID"]` and `ENV["OPENSKY_CLIENT_SECRET"]`. Mapillary needs a client access token of an application registered on mapillary.com, as `ENV["MAPILLARY_ACCESS_TOKEN"]` or the keyword `token`. The catalogue of the Copernicus Data Space Ecosystem needs no account; the files of its bands need one, as `ENV["CDSE_USERNAME"]` and `ENV["CDSE_PASSWORD"]`. USGS EarthExplorer needs a USGS account with access to its Machine-to-Machine API, as `ENV["USGS_USERNAME"]` and an application token, `ENV["USGS_TOKEN"]`. The catalogue of OpenTopography needs no key; its elevation models need an API key, as `ENV["OPENTOPOGRAPHY_API_KEY"]` or the keyword `key`. The bus trips of Singapore need an account key of LTA DataMall, as `ENV["LTA_ACCOUNT_KEY"]` or the keyword `key`. Overture Maps, OpenStreetMap, Eurostat, INSPIRE and the other sources of mobility need nothing.

The terms of each source apply to what is read from it: the Google Maps Platform Terms of Service to the maps, the licences of Overture Maps (ODbL, CDLA Permissive 2.0 and others, given for each feature in `license`) to its data, the Open Database License (ODbL) to the data of OpenStreetMap, the terms of use of the OpenSky Network to its data, and the terms of Mapillary, the Copernicus Data Space Ecosystem, USGS and OpenTopography, and of each dataset's provider, to theirs; ADAF's trained models are under CC BY-SA 4.0.

## Vignette

[vignette/SmartRegions.tex](vignette/SmartRegions.tex): what the package reads and from where, a worked example, and what it read from each source on the day the vignette was written. Pollis compiles it in Help > Documentation > Domain Package Vignettes once the package is installed.

## Licence

MIT.
