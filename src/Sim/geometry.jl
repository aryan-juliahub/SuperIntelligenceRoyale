const K_CIRCLE = 0x01
const K_RECT = 0x02
const K_POLY = 0x03
const F_MOVE = 0x01
const F_BULLET = 0x02

"""One primitive hitbox. Circle: (x0, y0) centre and `r`. Rect: min (x0, y0), max (x1, y1).
Polygon: AABB in x0..y1, vertices `p0+1 : p0+pn` of the polygon arrays."""
struct Shape
    kind::UInt8
    flags::UInt8
    x0::Float64; y0::Float64; x1::Float64; y1::Float64
    r::Float64
    p0::Int32; pn::Int32
    owner::Int32
end

struct StaticGrid
    nx::Int; ny::Int
    start::Vector{Int32}
    items::Vector{Int32}
end

hbkey(h) = String(h[Symbol("\$hitbox")])

"""Offset `(ox, oy)` turned by a building/obstacle orientation (quarter turns) and added to `(px, py)`."""
addadj(px, py, ox, oy, o) = o == 0 ? (px + ox, py + oy) : o == 1 ? (px + oy, py - ox) :
                            o == 2 ? (px - ox, py - oy) : (px - oy, py + ox)

function add_hitbox!(shapes, PX, PY, h, px, py, scale, o, flags, owner)
    t = hbkey(h)
    if t == "circle"
        pos = get(h, :position, nothing)
        ox = pos === nothing ? 0.0 : Float64(pos.x) * scale; oy = pos === nothing ? 0.0 : Float64(pos.y) * scale
        cx, cy = addadj(px, py, ox, oy, o)
        push!(shapes, Shape(K_CIRCLE, flags, cx, cy, 0.0, 0.0, Float64(h.radius) * scale, 0, 0, owner))
    elseif t == "rect"
        a1, b1 = addadj(px, py, h.min.x * scale, h.min.y * scale, o)
        a2, b2 = addadj(px, py, h.max.x * scale, h.max.y * scale, o)
        push!(shapes, Shape(K_RECT, flags, min(a1, a2), min(b1, b2), max(a1, a2), max(b1, b2), 0.0, 0, 0, owner))
    elseif t == "group"
        for c in h.hitboxes
            add_hitbox!(shapes, PX, PY, c, px, py, scale, o, flags, owner)
        end
    elseif t == "polygon"
        p0 = length(PX)
        for p in h.points
            x, y = addadj(px, py, Float64(p.x) * scale, Float64(p.y) * scale, o)
            push!(PX, x); push!(PY, y)
        end
        n = length(PX) - p0
        xs = @view PX[p0+1:end]; ys = @view PY[p0+1:end]
        push!(shapes, Shape(K_POLY, flags, minimum(xs), minimum(ys), maximum(xs), maximum(ys), 0.0, p0, n, owner))
    else
        error("unknown hitbox $t")
    end
end

shape_aabb(s::Shape) = s.kind == K_CIRCLE ? (s.x0 - s.r, s.y0 - s.r, s.x0 + s.r, s.y0 + s.r) : (s.x0, s.y0, s.x1, s.y1)

function build_grid(shapes, w, h)
    nx = ceil(Int, w / CELL); ny = ceil(Int, h / CELL)
    counts = zeros(Int32, nx * ny)
    each(f, s) = begin
        a, b, c, d = shape_aabb(s)
        for cy in clamp(floor(Int, b / CELL), 0, ny - 1):clamp(floor(Int, d / CELL), 0, ny - 1),
            cx in clamp(floor(Int, a / CELL), 0, nx - 1):clamp(floor(Int, c / CELL), 0, nx - 1)
            f(cy * nx + cx + 1)
        end
    end
    for s in shapes; each(c -> counts[c] += 1, s); end
    start = zeros(Int32, nx * ny + 1)
    for c in 1:nx*ny; start[c+1] = start[c] + counts[c]; end
    items = zeros(Int32, start[end]); fillp = copy(start)
    for (i, s) in enumerate(shapes)
        each(s) do c
            fillp[c] += 1; items[fillp[c]] = i
        end
    end
    StaticGrid(nx, ny, start, items)
end

"""Fill `w.cand` with live shapes carrying `mask` whose grid cells overlap the box; returns the count."""
function gather!(w, minx, miny, maxx, maxy, mask::UInt8)
    G = w.grid
    w.qid += one(UInt32); q = w.qid
    n = 0
    cx0 = clamp(floor(Int, minx / CELL), 0, G.nx - 1); cx1 = clamp(floor(Int, maxx / CELL), 0, G.nx - 1)
    cy0 = clamp(floor(Int, miny / CELL), 0, G.ny - 1); cy1 = clamp(floor(Int, maxy / CELL), 0, G.ny - 1)
    @inbounds for cy in cy0:cy1, cx in cx0:cx1
        c = cy * G.nx + cx + 1
        for k in G.start[c]+1:G.start[c+1]
            si = G.items[k]
            w.stamp[si] == q && continue
            w.stamp[si] = q
            s = w.shapes[si]
            (s.flags & mask) == 0 && continue
            w.obsAlive[s.owner] || continue
            a, b, cc, d = shape_aabb(s)
            (a > maxx || cc < minx || b > maxy || d < miny) && continue
            n += 1; w.cand[n] = si
        end
    end
    n
end

@inline function seg_circle(ax, ay, dx, dy, cx, cy, r)
    fx = ax - cx; fy = ay - cy
    c = fx * fx + fy * fy - r * r
    c <= 0 && return 0.0
    a = dx * dx + dy * dy
    b = 2 * (fx * dx + fy * dy)
    disc = b * b - 4 * a * c
    disc < 0 && return Inf
    t = (-b - sqrt(disc)) / (2a)
    0 <= t <= 1 ? t : Inf
end

@inline function seg_rect(ax, ay, dx, dy, minx, miny, maxx, maxy)
    tmin = 0.0; tmax = 1.0
    if abs(dx) < 1e-12
        (ax < minx || ax > maxx) && return Inf
    else
        inv = 1 / dx; t1 = (minx - ax) * inv; t2 = (maxx - ax) * inv
        t1 > t2 && ((t1, t2) = (t2, t1))
        tmin = max(tmin, t1); tmax = min(tmax, t2)
        tmin > tmax && return Inf
    end
    if abs(dy) < 1e-12
        (ay < miny || ay > maxy) && return Inf
    else
        inv = 1 / dy; t1 = (miny - ay) * inv; t2 = (maxy - ay) * inv
        t1 > t2 && ((t1, t2) = (t2, t1))
        tmin = max(tmin, t1); tmax = min(tmax, t2)
        tmin > tmax && return Inf
    end
    tmin
end

@inline function seg_seg(ax, ay, dx, dy, px, py, qx, qy)
    ex = qx - px; ey = qy - py
    den = dx * ey - dy * ex
    abs(den) < 1e-12 && return Inf
    wx = px - ax; wy = py - ay
    t = (wx * ey - wy * ex) / den; u = (wx * dy - wy * dx) / den
    (0 <= t <= 1 && 0 <= u <= 1) ? t : Inf
end

function seg_shape(w, s::Shape, ax, ay, dx, dy)
    if s.kind == K_CIRCLE
        return seg_circle(ax, ay, dx, dy, s.x0, s.y0, s.r)
    elseif s.kind == K_RECT
        return seg_rect(ax, ay, dx, dy, s.x0, s.y0, s.x1, s.y1)
    else
        best = Inf; n = s.pn; p0 = s.p0
        @inbounds for k in 1:n
            k2 = k == n ? 1 : k + 1
            t = seg_seg(ax, ay, dx, dy, w.px[p0+k], w.py[p0+k], w.px[p0+k2], w.py[p0+k2])
            best = min(best, t)
        end
        return best
    end
end

"""First hit along a→b against shapes with `mask`: (t in [0,1] or Inf, shape index)."""
function raycast(w, ax, ay, bx, by, mask::UInt8, anyhit::Bool)
    n = gather!(w, min(ax, bx), min(ay, by), max(ax, bx), max(ay, by), mask)
    dx = bx - ax; dy = by - ay
    best = Inf; bi = Int32(0)
    @inbounds for k in 1:n
        si = w.cand[k]
        t = seg_shape(w, w.shapes[si], ax, ay, dx, dy)
        if t < best
            best = t; bi = si
            anyhit && break
        end
    end
    best, bi
end

function point_in_poly(w, s::Shape, x, y)
    inside = false; n = s.pn; p0 = s.p0
    @inbounds for k in 1:n
        k2 = k == n ? 1 : k + 1
        xi = w.px[p0+k]; yi = w.py[p0+k]; xj = w.px[p0+k2]; yj = w.py[p0+k2]
        if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi
            inside = !inside
        end
    end
    inside
end

"""Push a circle at (x, y) out of shape `s`; returns (collided, x', y')."""
function resolve(w, s::Shape, x, y, r)
    if s.kind == K_CIRCLE
        dx = x - s.x0; dy = y - s.y0; rr = r + s.r; d2 = dx * dx + dy * dy
        d2 >= rr * rr && return (false, x, y)
        d = sqrt(d2)
        d < 1e-9 && ((dx, dy, d) = (1.0, 0.0, 1.0))
        pen = rr - d
        return (true, x + dx / d * pen, y + dy / d * pen)
    elseif s.kind == K_RECT
        if s.x0 <= x <= s.x1 && s.y0 <= y <= s.y1
            hx = (s.x1 - s.x0) / 2; hy = (s.y1 - s.y0) / 2
            px = x - (s.x0 + hx); py = y - (s.y0 + hy)
            xp = abs(px) - hx - r; yp = abs(py) - hy - r
            return xp > yp ? (true, x + (px > 0 ? 1 : -1) * -xp, y) : (true, x, y + (py > 0 ? 1 : -1) * -yp)
        end
        cx = clamp(x, s.x0, s.x1); cy = clamp(y, s.y0, s.y1)
        dx = x - cx; dy = y - cy; d2 = dx * dx + dy * dy
        d2 >= r * r && return (false, x, y)
        d = sqrt(d2)
        return (true, cx + dx / d * r, cy + dy / d * r)
    else
        best = Inf; bx = x; by = y; n = s.pn; p0 = s.p0
        @inbounds for k in 1:n
            k2 = k == n ? 1 : k + 1
            ax = w.px[p0+k]; ay = w.py[p0+k]; ex = w.px[p0+k2] - ax; ey = w.py[p0+k2] - ay
            t = clamp(((x - ax) * ex + (y - ay) * ey) / (ex * ex + ey * ey + 1e-12), 0.0, 1.0)
            qx = ax + t * ex; qy = ay + t * ey
            d2 = (x - qx)^2 + (y - qy)^2
            d2 < best && ((best, bx, by) = (d2, qx, qy))
        end
        inside = point_in_poly(w, s, x, y)
        (!inside && best >= r * r) && return (false, x, y)
        d = sqrt(best); dx = x - bx; dy = y - by
        d < 1e-9 && return (true, x, y)
        sgn = inside ? -1.0 : 1.0
        return (true, bx + sgn * dx / d * r, by + sgn * dy / d * r)
    end
end

function overlaps(w, x, y, r)
    n = gather!(w, x - r, y - r, x + r, y + r, F_MOVE)
    @inbounds for k in 1:n
        resolve(w, w.shapes[w.cand[k]], x, y, r)[1] && return true
    end
    false
end

"""Owner index of the first live obstacle with `mask` whose shape touches the circle, or 0."""
function circle_hit_obstacle(w, x, y, r, mask::UInt8)
    n = gather!(w, x - r, y - r, x + r, y + r, mask)
    @inbounds for k in 1:n
        s = w.shapes[w.cand[k]]
        resolve(w, s, x, y, r)[1] && return s.owner
    end
    Int32(0)
end

@inline los(w, ax, ay, bx, by) = isinf(raycast(w, ax, ay, bx, by, F_BULLET, true)[1])
