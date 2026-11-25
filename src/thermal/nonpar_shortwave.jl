module NonPARShortwave

export reconcile_nonpar_shortwave

const ROUNDOFF_TOLERANCE_W_M2 = 1e-9

"""
Preserve the input total shortwave and PAR while reconciling their non-PAR
direct and diffuse horizontal components. All inputs must be hourly mean W/m².

Valid source splits pass through. Tiny negative residuals are normalized to
zero with the other component taking the total. Substantially negative direct
non-PAR uses `:all_diffuse` (the entire residual is diffuse) or `:par_fraction`
(use the PAR beam fraction, or zero when total PAR is zero). An inconsistent
total or substantially negative diffuse residual requires separate review.
"""
function reconcile_nonpar_shortwave(global_shortwave::Real, diffuse_shortwave::Real,
        total_par::Real, diffuse_par::Real; allocation=:all_diffuse)
    (allocation === :all_diffuse || allocation === :par_fraction) ||
        throw(ArgumentError("non-PAR allocation must be all_diffuse or par_fraction"))
    all(value -> isfinite(value) && value >= 0,
        (global_shortwave, diffuse_shortwave, total_par, diffuse_par)) ||
        throw(ArgumentError("shortwave and PAR inputs must be finite and nonnegative"))
    diffuse_par <= total_par || throw(ArgumentError("diffuse PAR exceeds total PAR"))
    total_par <= global_shortwave || throw(ArgumentError("total PAR exceeds total shortwave"))

    global_shortwave, diffuse_shortwave, total_par, diffuse_par =
        promote(float(global_shortwave), float(diffuse_shortwave), float(total_par), float(diffuse_par))
    total_nonpar = global_shortwave - total_par
    raw_diffuse = diffuse_shortwave - diffuse_par
    raw_direct = total_nonpar - raw_diffuse
    raw_diffuse >= -ROUNDOFF_TOLERANCE_W_M2 ||
        throw(ArgumentError("diffuse PAR exceeds diffuse shortwave beyond roundoff"))
    if raw_diffuse < 0
        direct, diffuse, applied_allocation = total_nonpar, zero(total_nonpar), :roundoff
    elseif raw_direct < 0
        if raw_direct >= -ROUNDOFF_TOLERANCE_W_M2
            direct, applied_allocation = zero(total_nonpar), :roundoff
        elseif allocation == :par_fraction && total_par > 0
            direct = total_nonpar * ((total_par - diffuse_par) / total_par)
            applied_allocation = allocation
        else
            direct, applied_allocation = zero(total_nonpar), allocation
        end
        diffuse = total_nonpar - direct
    else
        direct, diffuse, applied_allocation = raw_direct, raw_diffuse, :source
    end
    return (; total_nonpar_W_m2=total_nonpar, raw_direct_W_m2=raw_direct,
        raw_diffuse_W_m2=raw_diffuse, direct_W_m2=direct, diffuse_W_m2=diffuse,
        adjusted=applied_allocation != :source, allocation=applied_allocation)
end

end # module NonPARShortwave
