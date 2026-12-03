
function solution_post_process!(
	solution::DefaultSolution{T},
	data::DefaultProblemData{T},
	variables::DefaultVariables{T},
	info::DefaultInfo{T},
	settings::Settings{T}
) where {T}

	solution.status = info.status
	is_infeasible   = status_is_infeasible(info.status)

    if is_infeasible
		solution.obj_val      = NaN
		solution.obj_val_dual = NaN
	else 
		solution.obj_val      = info.cost_primal
		solution.obj_val_dual = info.cost_dual
	end 

	solution.iterations  = info.iterations
	solution.r_prim 	 = info.res_primal
	solution.r_dual 	 = info.res_dual

	# unscale the variables to get a solution 
	# to the internal problem as we solved it 
	variables_unscale!(variables,data,is_infeasible)

	# unwind the presolve
	if !isnothing(data.presolver) 
		reverse_presolve!(data.presolver, solution, variables)
	else
		@. solution.x = variables.x
		@. solution.z = variables.z 
		@. solution.s = variables.s 
	end

	return nothing

end

function solution_finalize!(
	solution::DefaultSolution{T},
	info::DefaultInfo{T},
) where {T}

	solution.solve_time  = info.solve_time

end

