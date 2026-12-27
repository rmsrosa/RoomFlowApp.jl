# Color maps with 256 entries, stored as 0xAARRGGBB.
function palette(stops::Vector{NTuple{3,Int}})
    colors = Vector{UInt32}(undef, 256)
    for i in 0:255
        t = i/255*(length(stops) - 1)
        k = min(floor(Int, t), length(stops) - 2)
        a = t - k
        c = 0xff000000
        for j in 1:3
            value = round(Int, (1-a)*stops[k+1][j] + a*stops[k+2][j])
            c |= UInt32(value) << (8*(3-j))
        end
        colors[i+1] = c
    end
    return colors
end

const PALETTES = [
    palette([(28,63,170), (45,110,220), (110,185,245), (222,240,245), (250,222,110), (240,130,45), (186,28,28)]),
    palette([(10,18,40), (24,60,110), (20,120,140), (90,190,130), (240,230,110)]),
    palette([(30,80,190), (110,165,235), (238,240,242), (240,150,110), (185,35,45)]),
]
