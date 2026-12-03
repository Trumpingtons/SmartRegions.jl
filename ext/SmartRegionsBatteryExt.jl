# The schedule of a battery that shaves the peak of the power drawn from the grid, as a linear programme of JuMP solved
# by HiGHS

module SmartRegionsBatteryExt

using SmartRegions, JuMP, HiGHS
import SmartRegions: battery_peakshave

function battery_peakshave(load, pv; capacity::Real, power::Real, efficiency::Real = 0.95, initial::Real = 0.5)
	n = length(load)
	length(pv) == n || throw(ArgumentError("load and pv need the same number of hours"))
	net = Float64.(collect(load)) .- Float64.(collect(pv))
	m = Model(HiGHS.Optimizer)
	set_silent(m)
	@variable(m, 0 <= charge[1:n] <= power)
	@variable(m, 0 <= discharge[1:n] <= power)
	@variable(m, 0 <= soc[1:n] <= capacity)
	@variable(m, drawn[1:n] >= 0)  # from the grid
	@variable(m, sent[1:n] >= 0)  # to the grid
	@variable(m, peak >= 0)
	@constraint(m, [t in 1:n], drawn[t] - sent[t] == net[t] + charge[t] - discharge[t])
	@constraint(m, [t in 1:n], soc[t] == (t == 1 ? initial * capacity : soc[t-1]) + efficiency * charge[t] - discharge[t] / efficiency)
	@constraint(m, soc[n] >= initial * capacity)
	@constraint(m, [t in 1:n], drawn[t] <= peak)
	@objective(m, Min, peak + 1e-4 * sum(drawn))  # the peak first, then the energy drawn
	optimize!(m)
	is_solved_and_feasible(m) || error("The battery schedule could not be solved: $(termination_status(m))")
	c, d = value.(charge), value.(discharge)
	return (; charge = c, discharge = d, soc = value.(soc), grid = net .+ c .- d, peak = value(peak))
end

end
