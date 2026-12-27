# RoomFlowApp.jl

An interactive simulator of air flow and heat in a room, written in Julia with
a [Strata](https://github.com/dustinthomas/Strata.jl) interface and compiled to
WebAssembly with [WasmTarget](https://github.com/GroupTherapyOrg/WasmTarget.jl).
It runs entirely in the browser. The layout follows
[PhasePortraitApp.jl](https://github.com/rmsrosa/PhasePortraitApp.jl).

Once GitHub Pages is on, the simulator is at
<https://rmsrosa.github.io/RoomFlowApp.jl/>.

Drag fans, windows, air conditioners and furniture, tap one to edit it, divide
the space into up to four rooms with interior walls, and compare two scenes
under the same physics.

For cooling one room from another, load *AC next door* into A and *AC next door,
fan* into B under **Ready-made scenes**.

## Saving and sharing

**Copy link** puts both rooms and all the settings after the `#` of the address.
**My scenes** keeps named scenes in the browser's local storage, on that device
only. Both store the setup and not the state of the air. The format is in
`apps/strata/share.jl`: a version number and integers, checked when read.

## Organization

| Folder | Contents |
| --- | --- |
| `src/` | The solver and the scene. No dependencies. |
| `apps/strata/` | State, drawing, controls and the scene format, independent of the browser. |
| `apps/wasm/` | Browser entry points, host page, worker, build and tests. |

To add a kind of object, give it a constant and a solid shape in `src/scene.jl`
and a drawing in `draw_item!` in `apps/strata/viewer.jl`.

## Build

With Julia 1.12.7 and system FreeType, from this folder:

```sh
julia +1.12.7 --project=. -e 'using Pkg; Pkg.test()'
julia +1.12.7 --project=apps/wasm -e 'using Pkg; Pkg.instantiate()'
julia +1.12.7 -O0 --project=apps/wasm apps/wasm/build.jl
python -m http.server --directory apps/wasm/dist
```

The build itself takes 6 to 8 minutes on a two-core machine. While working on
`src/` use the native tests, and compile when they pass. After a change in
`host.js`, `worker.js` or `index.html`, or of the version in `Project.toml`, it is
enough to run `julia apps/wasm/site.jl`.

`python apps/wasm/bundle.py room.html` packs the site into one file of about
0.7 MB that opens without a server. `smoke.py` exercises the site in Chromium
and `share_test.jl` the scene format. `parity.mjs` (Node 24) and `parity.jl`
print the same digits when WebAssembly agrees with native Julia. The workflow in `.github/` runs
all of this and publishes to GitHub Pages when started by hand on `main`,
after choosing **GitHub Actions** under Settings → Pages.

## Model

Boussinesq equations in two dimensions with a constant effective viscosity:

    u_t + div(u u) = -grad p + nu lap u + fans + beta g (T - T_out) e_y,   div u = 0
    T_t + div(u T) = (nu/Pr) lap T + heat exchange with walls and furniture

* Staggered (MAC) grid with square cells, finite volumes, projection method.
* Van Leer limited Lax-Wendroff advection: second order where the solution is
  smooth, and no new temperature extrema at fronts.
* Solids block cell faces, so nothing leaks through them. Moving an object only
  recomputes the face coefficients.
* The pressure equation is solved by conjugate gradients preconditioned with
  one multigrid cycle, started from the previous pressure.
* A fan is a strip of body force with a linear pressure curve.
* An air conditioner takes in room air at the top and returns the same amount at
  the bottom, colder by its BTU/h over the heat capacity of the flow. The power
  is spread over the depth of the room, a setting. The thermostat reads the mean
  temperature of the unit's room and the outlet stays above 8 °C.
* Interior walls are insulated and have one opening.
* A window is an open boundary: air enters with zero total pressure
  (Bernoulli, from air at rest outside) and leaves against zero pressure.

### Why not the periodic FFTW solver?

NSEPeriodic2D is the better tool for homogeneous turbulence, but here:

* FFTW is a C library, and WasmTarget compiles only Julia code. A Julia FFT
  would be needed.
* A room is not periodic, and windows need open boundaries.
* With volume penalization the walls are only as good as the penalty, which
  makes the equations stiff, and the velocity has a kink at every wall. The
  spectral accuracy is lost while its cost remains.
* Temperature fronts produce Gibbs oscillations in a Fourier basis.

### Reynolds number

With the viscosity of air, 1.5e-5 m²/s, a 0.7 m fan at 2 m/s has Re ≈ 90,000.
That is not low, and no interactive grid resolves it. The default effective
viscosity, 1e-3 m²/s, gives Re = 1400. The limiter adds dissipation at the grid
scale. The large eddies are plausible, the details are not a prediction.

## Validation

| Case | This solver | Reference |
| --- | --- | --- |
| Lid-driven cavity, Re = 100, 64², min u | -0.2121 | -0.2109 (Ghia et al. 1982) |
| same, min v / max v | -0.2511 / 0.1783 | -0.2453 / 0.1753 |
| Heated cavity, Ra = 1e5, 64², mean Nu | 4.56 | 4.519 (de Vahl Davis 1983) |

The tests also check that the air loses the heat an air conditioner removes, the
divergence, the balance of the window flow, the
temperature bounds, conservation in a sealed room, and moving objects.

## Limits

* Two dimensions: a fan is an infinitely long blade, and large eddies merge
  instead of breaking up. A chair or table blocks the whole depth of the room,
  and a door is as wide as the room is deep. For a real door, reduce the opening.
* In a room with one opening, all the air that enters must leave through it.
* No humidity, radiation, wind outside, or heat capacity of the walls.
* Tested in Chromium 159 (Playwright) and Node 24. Node 22 rejects the module.
