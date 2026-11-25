export saturation_vapour_pressure_bar, fruit_temperature_bounds_K

"""
Accepted temperature bounds (K) for the selected surface-pressure calculation.

`:fishman_1998` preserves the original approximation's 283–323 K domain.
`:ashrae_hyland_wexler` uses 223.15–323.15 K (−50 to 50 °C), the explicitly
selected implementation range associated with the tomato source's Td2svp code.
These are calculation bounds, not demonstrated fruit physiological limits.
"""
function fruit_temperature_bounds_K(model::Symbol)
    model === :fishman_1998 && return (283.0, 323.0)
    model === :ashrae_hyland_wexler && return (223.15, 323.15)
    throw(ArgumentError("Unknown saturation pressure model $model; use :fishman_1998 or :ashrae_hyland_wexler"))
end

"""
Saturation vapour pressure in bar, with explicit temperature input in kelvins.

The default `:fishman_1998` retains the original rounded exponential and its
evaluation order. `:ashrae_hyland_wexler` follows Td2svp in the supplementary
code of DOI 10.1093/jxb/erag331, pp.36–39: ice at T <= 273.15 K, liquid water
above it. Coefficients agree with ASHRAE Fundamentals 2017, chapter 1, Eqs.5–6.
Natural logarithms yield pressure in Pa; division by 100000 converts to bar.
The source's warm-branch comment says kPa, conflicting with its function header,
printed numerical tests and ASHRAE; the numerical Pa basis is used explicitly.

No pressure enhancement, smoothing, clipping or biological parameter changes
are introduced. The source's phase switch is a vapour-pressure convention, not
a model of fruit freezing, frost injury, supercooling or cold acclimation.
"""
function saturation_vapour_pressure_bar(temperature_K::Real;
        model::Symbol=:fishman_1998)
    lower, upper = fruit_temperature_bounds_K(model)
    t = checked(temperature_K, :temperature_K; lower, upper)
    if model === :fishman_1998
        return 0.008048*exp(0.0547*(t-273.15))
    end
    # Preserve the source's explicit sums and 0 °C phase boundary.
    ln_pressure_Pa = if t <= 273.15
        -5.6745359e3/t + 6.3925247 - 9.6778430e-3*t +
            6.2215701e-7*t^2 + 2.0747825e-9*t^3 -
            9.4840240e-13*t^4 + 4.1635019*log(t)
    else
        -5.8002206e3/t + 1.3914993 - 4.8640239e-2*t +
            4.1764768e-5*t^2 - 1.4452093e-8*t^3 + 6.5459673*log(t)
    end
    checked(exp(ln_pressure_Pa)/100000.0, :saturation_vapour_pressure_bar; positive=true)
end
