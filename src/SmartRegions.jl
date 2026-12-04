"""
    SmartRegions

Open data of places for smart cities and regions, read into DuckDB from Julia: the buildings, places and other
features of Overture Maps, the aircraft and flights of the OpenSky Network, the street-level images and map features
of Mapillary, the satellite scenes of the Copernicus Data Space Ecosystem and USGS EarthExplorer, the elevation models
of OpenTopography, the features of OpenStreetMap (from the Overpass API and Geofabrik) and its street networks, with
their fastest routes and travel times, the geographic files of Eurostat's GISCO and Eurostat's tables, INSPIRE's
datasets and the features of their download services, flows of commuters and trips between zones, counts of road
traffic and the flights of the OpenSky Network's flight list, the hourly counts of the road sections of Paris, with
their fundamental diagram and the timings of their junctions by Webster's method, the service of each route of a GTFS
timetable, the stations of a bike-sharing system from its GBFS feed, the hourly meters and weather of the buildings of
the Building Data Genome 2, with the shape of their daily load, their time-of-week-and-temperature baselines and the
variations of the heat load of a network, the hourly output of a photovoltaic system from PVGIS and the schedules of a
battery beside a building, the electricity of France from RTE's éCO2mix, the hourly air quality of European cities from
the European Environment Agency, the sanitary checks of drinking water in France from Hub'Eau, the river levels, flood
warnings, flows and rainfall of England from the Environment Agency, with the storms, quickflow, curve numbers, baseflow
index and flashiness of a stream, the hourly observations of Météo-France's weather stations, the daily fill levels of the
smart bins of Wyndham City Council, with their collections and the rounds that serve the bins due, the monthly tonnage
of New York City's collections, the urban centres of the Global Human Settlement Layer, with their growth and land
use efficiency, and its 100 m grids of built-up surface, with a cellular automaton of urban growth calibrated on them,
the entropy of the mix of land uses and the Spacematrix measures of density, the datasets of Socrata's open data
portals, among them New York City's 311 service requests, Chicago's building permits and Cambridge's participatory
budgeting, with tickets split among crews and a budget allocated by its votes, the census tracts and American Community
Survey tables of the United States Census Bureau, and the concentration index of a service by income, the parcels declared by France's farmers each year, with the crops grown
on the same land from year to year, the Sentinel-2 scenes of a field from Earth Search, with its cells and fuzzy zones,
the daily weather of NASA POWER or of ERA5 through Open-Meteo, with growing degree-days, and the soil properties of SoilGrids, with the texture class,
the groundwater levels, river flows and water withdrawals of France from Hub'Eau, with the trend of a series and the low
flows of a river, the reference evapotranspiration, crop coefficients and soil water balance of FAO-56, the water a soil
holds by Saxton and Rawls, and the Standardised Precipitation Index, the residents of the GHSL's grid within a square on
the ground, the urban clusters of the Degree of Urbanisation and the residents within a distance of roads, stops or
services, OpenStreetMap's all-season roads and its services, the travel time from every node of a street network to
the nearest service, the departures of each stop of a GTFS timetable, the eligibility of France's premises to fixed
broadband and its mobile sites from Arcep, and the tiles of the speeds measured by Ookla's Speedtest, the annual
maps of land cover of Impact Observatory and ESA WorldCover, Hansen's forest change and CORINE Land Cover with its
changes, the median NDVI of a season of Sentinel-2, the cross-tabulation of two maps with the components of change and
the quantity and allocation disagreement of Pontius, and landscape metrics with the effective mesh size, the hourly
output of fixed and tracking photovoltaic systems from PVGIS, ERA5's hourly wind with Weibull fits and turbine power
curves, the Copernicus DEM, the distance from each cell of a grid to the nearest marked cell, and OpenStreetMap's power
network and protected areas, the burned area of MODIS and the burn severity of Sentinel-2, the river discharge of GloFAS,
the earthquakes of the FDSN event services with the magnitude of completeness, the b-value and the decay of
aftershocks, the indices of extreme temperature of the ETCCDI, the annual extremes and their Gumbel and GEV
distributions by L-moments, the tracks of tropical storms of IBTrACS, NASA's Global Landslide Catalog with the rain
before each landslide and rainfall thresholds,
pages of Google's 2D and 3D maps with
features of one's own drawn on them, and, for archaeological prospection, relief visualisations of lidar terrain models and the
candidate features found in them, with the scheduled monuments of England to set them beside, and pages of these
rasters beside imagery of the same ground. The functions that read
data take a DuckDB connection with the extensions
`spatial` and, for files over HTTPS, `httpfs` loaded, and write tables in it, or return SQL that reads what they
downloaded; the map functions write an HTML page and return its path.
"""
module SmartRegions

using DBInterface, Dates, Downloads, Tables, EzXML, Graphs, SparseArrays, ZipArchives, LinearAlgebra, Statistics
using DataStructures: BinaryMinHeap
using SpecialFunctions: gamma, gamma_inc, erfinv, erfc

# Places: boxes, projections and GeoJSON
export around, utmzone, geojson, projected_box, columns_table
# Google's 2D and 3D maps
export googlemap, googlemap3d
# Overture Maps
export overture_release, overture
# The OpenSky Network
export opensky, opensky_states, opensky_track, opensky_flights, opensky_credits, has_opensky_client
# Mapillary
export mapillary, mapillary_coverage, mapillary_images, mapillary_thumbnails, mapillary_features, mapillary_near, mapillary_image
# The Copernicus Data Space Ecosystem
export copernicus_scenes, copernicus_band
# USGS EarthExplorer
export usgs, usgs_logout, usgs_scenes, usgs_download, usgs_bands, usgs_dem
# OpenTopography
export opentopography_catalog, opentopography_dem
# OpenStreetMap and Geofabrik
export osm_overpass, osm_read, geofabrik_file, geofabrik_layer, geofabrik_extract, geofabrik_earlier
# Street networks
export osm_streets, street_network, nearest_node, fastest_route, travel_times, service_areas, travel_matrix
# Eurostat and GISCO
export gisco_files, gisco_file, eurostat, vector_units
# INSPIRE
export inspire_search, inspire_countries, wfs_features, atom_files, atom_features, ogc_features
# Mobility
export commuting_flows, trip_flows, given_flows, traffic_counts, given_counts, flight_list, air_flights
# Urban mobility: road counters, the fundamental diagram, signal timings, transit service and bike sharing
export road_sections, road_hours, counter_summary, fundamental_diagram, junction_approaches, approach_lanes, signal_phases, webster
export gtfs_feed, gtfs_day, route_service, gbfs_stations
# Smart buildings and energy grids: building meters and weather, load shapes, baselines, heat loads, solar output, batteries and the grid
export bdg2_buildings, bdg2_readings, bdg2_weather, load_shape, towt_fit, towt_predict, baseline_metrics, heat_variations
export pvgis_hourly, battery_selfuse, battery_peakshave, eco2mix
# Urban climate and environmental resilience: weather stations, river flows and rainfall, storm runoff, river levels and floods, drinking water and air quality
export meteofrance_hourly, hydrology_stations, hydrology_readings, storm_events, event_quickflow, curve_number, curve_runoff, baseflow_index, flashiness
export river_levels, level_history, flood_warnings, drinking_water, eea_cities, eea_airquality
# Smart waste and the circular economy: the fill levels of smart bins and their collections, collection rounds and the tonnage of a city
export wyndham_bins, bin_cycles, collection_tour, dsny_tonnage
# Land use and spatial planning: the urban centres and the 100 m grids of the Global Human Settlement Layer, a cellular automaton of urban growth, the mix of land uses and the density of buildings
export ghsl_centres, mollweide, ghsl_grid, neighbour_share, growth_model, grow_built, figure_of_merit, land_use_mix, spacematrix
# Access to public services and citizen engagement: the open data of cities through Socrata, service requests, permits and participatory budgets, census tracts and the American Community Survey, crews, budgets and the concentration index
export socrata, nyc_requests, chicago_permits, cambridge_budgeting, us_tracts, acs_table, crew_split, budget_allocation, concentration_index
# Precision agriculture: France's declared parcels, crop rotations, Sentinel-2 over a field, fuzzy zones, NASA POWER, ERA5 and SoilGrids
export rpg_parcels, crop_sequences, crop_transitions, rotation_measures, sentinel2_scenes, field_pixels, fuzzy_zones, nasa_power, era5_daily, degree_days, soilgrids, texture_class
# Water resources and irrigation: Hub'Eau's groundwater levels, river flows and withdrawals, FAO-56, Saxton and Rawls, the SPI, trends and low flows
export groundwater_wells, groundwater_levels, river_gauges, river_flows, water_withdrawals, vapour_pressure, extraterrestrial_radiation, wind_2m, reference_et,
	crop_coefficient, soil_water_balance, available_water, gamma_parameters, precipitation_spi, mann_kendall, sens_slope, low_flows, flow_duration, dry_quantile
# Rural access and connectivity: distances from GHSL cells, urban clusters, services, stops, ARCEP's broadband and mobile sites, Ookla's speeds
export inverse_mollweide, ghsl_square, nearest_point, urban_clusters, share_within, road_points, ALL_SEASON, SEASONAL_SURFACES, osm_services, time_to_nearest,
	stop_departures, arcep_broadband, arcep_sites, quadkey, ookla_quarters, ookla_tiles
# Land cover change: annual maps and their changes, Hansen's forest change, CORINE Land Cover, the NDVI of a season, landscape metrics
export IO_CLASSES, WORLDCOVER_CLASSES, COMMON_CLASSES, IO_COMMON, WORLDCOVER_COMMON, CORINE_CLASSES, CORINE_LEVEL1, land_cover, forest_change, season_ndvi,
	cell_polygons, recoded, cross_tabulation, change_components, map_agreement, patches, landscape_metrics, corine, corine_changes
# Renewable energy siting: PVGIS's fixed and tracking systems, ERA5's hourly wind, Weibull fits, turbine power curves, the Copernicus DEM, cells under geometries, distances on a grid, OpenStreetMap's power network and protected areas
export TURBINES, pvgis_series, era5_hourly, weibull_fit, wind_power_density, turbine_curve, turbine_output, wind_sectors, distance_to, osm_power, osm_protected, copernicus_dem, utm_grid, burned_cells
# Natural hazards: MODIS's burned area and Sentinel-2's burn severity, GloFAS's discharge, annual extremes and their distributions, earthquakes, extreme temperature, tropical storms, landslides
export burned_area, burn_severity, glofas_discharge, annual_maxima, lmoments, gumbel_fit, gev_fit, return_level, return_period, empirical_return_period,
	fdsn_events, completeness_magnitude, b_value, omori_fit, calendar_percentile, spells, climate_indices, ibtracs, saffir_simpson, storms_near,
	landslide_catalog, era5_before, rain_event, power_threshold, frequency_ratio
# Relief visualisation
export local_relief, sky_view_factor, openness, terrain_slope, shaded_relief, layered_image
# Candidate features and known sites
export fill_depressions, regions, find_mounds, find_pits, find_regions, feature_template, template_scores, find_templates
export scheduled_monuments, candidates_table, save_candidates, feature_outlines
# Maps of terrain models
export terrain_maps

include("places.jl")
include("google.jl")
include("overture.jl")
include("opensky.jl")
include("mapillary.jl")
include("copernicus.jl")
include("usgs.jl")
include("opentopography.jl")
include("osm.jl")
include("streets.jl")
include("gisco.jl")
include("inspire.jl")
include("mobility.jl")
include("urban.jl")
include("energy.jl")
include("resilience.jl")
include("waste.jl")
include("landuse.jl")
include("civic.jl")
include("agriculture.jl")
include("water.jl")
include("access.jl")
include("landcover.jl")
include("siting.jl")
include("hazards.jl")
include("relief.jl")
include("features.jl")
include("maps.jl")

end
