package unpaint

import "core:fmt"
import "core:image/png"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

V2 :: [2]f32
V3 :: [3]f32

STEP_FLAT :: 4
CORE_MIN :: 6
STEP_COST :: 6
STRANGE :: 24
WIDE_MIN :: 6
NEAR_EYE :: 12
SPREAD :: 8
FADE :: 8
FADE_MIN :: 40
TEETH :: 3
TOOTH :: 14
ALIKE :: 4
SPECK :: 40
LINE_STEP :: 14
LINE_MIN :: 8
CORNER :: 0.62
SEEN :: 12
TIGHT :: 0.18
LOOSE :: 0.8
UNDER :: 2.0
COLOURS_MOST :: 72
SETTLE :: 6
JOG :: 0.2
SMOOTH :: 2
NEAR_BAD :: 2.5
SLIM :: 0.0044
PLAIN :: 8
BETWEEN :: 9
ENGINE_SLIM :: 0.00392
GAP :: 0.2
SHOWS :: 25
GROW :: 2.0
ROAM :: 0.5

W, H: int
img: []V3
label: []i32
ref: []i32
mean: [dynamic]V3
area: [dynamic]int

Stroke :: struct { ellipse: bool, color: V3, ink: int, pts: []V2, wid: []f32, c, ax, r: V2 }
strokes: [dynamic]Stroke

Dot :: struct { p: V2, sharp: bool }
Chain :: struct { a, b: int, left, right: i32, pts: [dynamic]V2, dots: []Dot, reach: []f32 }
chains: [dynamic]Chain

find :: proc(p: []i32, i: i32) -> i32 {
	i := i
	for p[i] != i {p[i] = p[p[i]]; i = p[i]}
	return i
}

maxdiff :: proc(a, b: V3) -> f32 {d := linalg.abs(a - b); return max(d.x, d.y, d.z)}

lab :: proc(c: V3) -> V3 {
	l: V3
	for i in 0 ..< 3 {
		v := c[i] / 255
		l[i] = v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4)
	}
	f :: proc(t: f32) -> f32 {return t > 0.008856 ? math.pow(t, 1.0 / 3.0) : 7.787 * t + 16.0 / 116.0}
	x := f((0.4124 * l.x + 0.3576 * l.y + 0.1805 * l.z) / 0.95047)
	y := f(0.2126 * l.x + 0.7152 * l.y + 0.0722 * l.z)
	z := f((0.0193 * l.x + 0.1192 * l.y + 0.9505 * l.z) / 1.08883)
	return {116 * y - 16, 500 * (x - y), 200 * (y - z)}
}

find_cores :: proc() {
	n := W * H
	p := make([]i32, n)
	flat := make([]bool, n)
	for i in 0 ..< n do p[i] = i32(i)
	for y in 0 ..< H do for x in 0 ..< W {
		i := y * W + x
		c := img[i]
		m: f32 = 0
		if x > 0 do m = max(m, maxdiff(c, img[i - 1]))
		if x < W - 1 do m = max(m, maxdiff(c, img[i + 1]))
		if y > 0 do m = max(m, maxdiff(c, img[i - W]))
		if y < H - 1 do m = max(m, maxdiff(c, img[i + W]))
		flat[i] = m <= STEP_FLAT
	}
	for y in 0 ..< H do for x in 0 ..< W {
		i := y * W + x
		if !flat[i] do continue
		if x > 0 && flat[i - 1] do p[find(p, i32(i))] = find(p, i32(i - 1))
		if y > 0 && flat[i - W] do p[find(p, i32(i))] = find(p, i32(i - W))
	}
	count := make([]i32, n)
	id := make([]i32, n)
	for i in 0 ..< n do if flat[i] do count[find(p, i32(i))] += 1
	next: i32 = 0
	for i in 0 ..< n {
		label[i] = -1
		if !flat[i] do continue
		r := find(p, i32(i))
		if count[r] < CORE_MIN do continue
		if id[r] == 0 {next += 1; id[r] = next}
		label[i] = id[r] - 1
		ref[i] = i32(i)
	}
	resize(&mean, int(next))
	resize(&area, int(next))
}

split_shading :: proc() {
	soft := make([]V3, W * H)
	for y in 0 ..< H do for x in 0 ..< W {
		n: f32
		for v in max(y - 1, 0) ..= min(y + 1, H - 1) do for u in max(x - 1, 0) ..= min(x + 1, W - 1) {
			if label[v * W + u] != label[y * W + x] do continue
			soft[y * W + x] += img[v * W + u]; n += 1
		}
		soft[y * W + x] /= n
	}
	for _ in 0 ..< 3 {
		n := len(mean)
		mid := make([]V3, n); many := make([]f32, n); sq := make([][6]f32, n); axis := make([]V3, n)
		for l, i in label do if l >= 0 { mid[l] += soft[i]; many[l] += 1 }
		for &m, l in mid do m /= max(many[l], 1)
		for l, i in label do if l >= 0 {
			d := soft[i] - mid[l]
			sq[l] += {d.x * d.x, d.y * d.y, d.z * d.z, d.x * d.y, d.x * d.z, d.y * d.z}
		}
		cut := 0
		for l in 0 ..< n {
			q := sq[l] / max(many[l], 1)
			if many[l] < 40 || math.sqrt(q[0] + q[1] + q[2]) < SPREAD do continue
			a := V3{1, 1, 1}
			for _ in 0 ..< 12 do a = linalg.normalize0(V3{q[0] * a.x + q[3] * a.y + q[4] * a.z, q[3] * a.x + q[1] * a.y + q[5] * a.z, q[4] * a.x + q[5] * a.y + q[2] * a.z})
			axis[l] = a; cut += 1
		}
		if cut == 0 do break
		side := make([]i32, W * H)
		p := make([]i32, W * H)
		for l, i in label {
			p[i] = i32(i)
			side[i] = l < 0 ? -1 : l * 2 + (axis[l] != {} && linalg.dot(soft[i] - mid[l], axis[l]) > 0 ? 1 : 0)
		}
		for y in 0 ..< H do for x in 0 ..< W {
			i := y * W + x
			if side[i] < 0 do continue
			if x > 0 && side[i - 1] == side[i] do p[find(p, i32(i))] = find(p, i32(i - 1))
			if y > 0 && side[i - W] == side[i] do p[find(p, i32(i))] = find(p, i32(i - W))
		}
		id := make([]i32, W * H)
		next: i32
		for &l, i in label {
			if l < 0 do continue
			r := find(p, i32(i))
			if id[r] == 0 { next += 1; id[r] = next }
			l = id[r] - 1
		}
		resize(&mean, int(next)); resize(&area, int(next))
	}
}

find_lines :: proc() {
	tone := make([]f32, W * H)
	for c, i in img do tone[i] = linalg.dot(c, V3{0.3, 0.59, 0.11})
	way := make([]i8, W * H)
	ACROSS := [4][2]int{{1, 0}, {0, 1}, {1, 1}, {1, -1}}
	for y in 3 ..< H - 3 do for x in 3 ..< W - 3 {
		i := y * W + x
		if label[i] >= 0 do continue
		best: f32 = LINE_STEP
		for d in ACROSS {
			o := d.y * W + d.x
			for s in ([2]f32{1, -1}) {
				c := tone[i] * s
				if c < tone[i - o] * s || c < tone[i + o] * s do continue
				k := c - max(min(tone[i - 2 * o] * s, tone[i - o] * s), min(tone[i + 2 * o] * s, tone[i + o] * s))
				if k > best { best = k; way[i] = i8(s) }
			}
		}
	}
	comp: [dynamic]i32
	for s in 0 ..< W * H {
		if way[s] == 0 do continue
		sign := way[s]
		clear(&comp); append(&comp, i32(s)); way[s] = 0
		sum := img[s]
		for k := 0; k < len(comp); k += 1 {
			q := int(comp[k])
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				j := q + dy * W + dx
				if way[j] != sign || maxdiff(img[j], img[q]) > 30 || maxdiff(img[j], sum / f32(len(comp))) > 45 do continue
				way[j] = 0; sum += img[j]
				append(&comp, i32(j))
			}
		}
		if len(comp) < LINE_MIN do continue
		l := i32(len(mean))
		append(&mean, sum / f32(len(comp))); append(&area, len(comp))
		for q in comp { label[q] = l; ref[q] = q }
	}
}

flood :: proc() {
	Item :: struct {
		at, src, lab: i32,
		steps:        i32,
	}
	buckets: [600][dynamic]Item
	push :: proc(b: ^[600][dynamic]Item, x, y: int, src, l: i32, steps: i32, low: ^int) {
		if x < 0 || y < 0 || x >= W || y >= H do return
		j := y * W + x
		if label[j] >= 0 do return
		k := min(int(linalg.length(img[j] - img[src])) + int(steps) * STEP_COST, 599)
		append(&b[k], Item{i32(j), src, l, steps})
		if k < low^ do low^ = k
	}
	low := 599
	for y in 0 ..< H do for x in 0 ..< W {
		i := y * W + x
		if label[i] < 0 do continue
		s, l := i32(i), label[i]
		push(&buckets, x - 1, y, s, l, 1, &low)
		push(&buckets, x + 1, y, s, l, 1, &low)
		push(&buckets, x, y - 1, s, l, 1, &low)
		push(&buckets, x, y + 1, s, l, 1, &low)
	}
	for k := low; k < 600; {
		if len(buckets[k]) == 0 {k += 1; continue}
		it := pop(&buckets[k])
		if label[it.at] >= 0 do continue
		label[it.at] = it.lab
		ref[it.at] = it.src
		x, y := int(it.at) % W, int(it.at) / W
		low = k
		push(&buckets, x - 1, y, it.src, it.lab, it.steps + 1, &low)
		push(&buckets, x + 1, y, it.src, it.lab, it.steps + 1, &low)
		push(&buckets, x, y - 1, it.src, it.lab, it.steps + 1, &low)
		push(&buckets, x, y + 1, it.src, it.lab, it.steps + 1, &low)
		k = low
	}
}

measure_regions :: proc() {
	slice.fill(mean[:], V3{})
	slice.fill(area[:], 0)
	w := make([]f32, len(mean))
	for i in 0 ..< W * H {
		l := label[i]
		k: f32 = int(ref[i]) == i ? 1 : 0.001
		mean[l] += img[i] * k
		w[l] += k
		area[l] += 1
	}
	for &m, l in mean do if w[l] > 0 do m /= w[l]
}

strangeness :: proc(x, y: int) -> f32 {
	i := y * W + x
	c := img[i]
	best := linalg.length(c - img[ref[i]])
	if best < 6 do return best
	ls: [8]i32
	cs: [8]V3
	n := 0
	for dy in -2 ..= 2 do for dx in -2 ..= 2 {
		u, v := x + dx, y + dy
		if u < 0 || v < 0 || u >= W || v >= H do continue
		j := v * W + u
		seen := false
		for q in 0 ..< n do if ls[q] == label[j] {seen = true; break}
		if seen || n == 8 do continue
		ls[n] = label[j]
		cs[n] = img[ref[j]]
		n += 1
	}
	for a in 0 ..< n do for b in a + 1 ..< n {
		d := cs[b] - cs[a]
		t := clamp(linalg.dot(c - cs[a], d) / max(linalg.dot(d, d), 1), 0, 1)
		best = min(best, linalg.length(c - cs[a] - d * t))
	}
	for a in 0 ..< n do for b in a + 1 ..< n do for e in b + 1 ..< n {
		u, v, w := cs[b] - cs[a], cs[e] - cs[a], c - cs[a]
		uu, uv, vv := linalg.dot(u, u), linalg.dot(u, v), linalg.dot(v, v)
		wu, wv := linalg.dot(w, u), linalg.dot(w, v)
		det := uu * vv - uv * uv
		if det < 1 do continue
		p, q := (wu * vv - wv * uv) / det, (wv * uu - wu * uv) / det
		if p >= 0 && q >= 0 && p + q <= 1 do best = min(best, linalg.length(w - u * p - v * q))
	}
	return best
}

find_bands :: proc() {
	off := make([]bool, W * H)
	for i in 0 ..< W * H do off[i] = linalg.length(img[i] - img[ref[i]]) > STRANGE
	thick := make([]bool, W * H)
	for y in 1 ..< H - 1 do for x in 1 ..< W - 1 {
		all := true
		for v in y - 1 ..= y + 1 do for u in x - 1 ..= x + 1 do all &&= off[v * W + u]
		thick[y * W + x] = all
	}
	comp: [dynamic]i32
	for s in 0 ..< W * H {
		if !thick[s] do continue
		clear(&comp); append(&comp, i32(s)); thick[s] = false
		sum := img[s]
		for k := 0; k < len(comp); k += 1 {
			for d in ([4]int{-1, 1, -W, W}) {
				j := int(comp[k]) + d
				if !thick[j] || linalg.length(img[j] - sum / f32(len(comp))) > 40 do continue
				thick[j] = false; sum += img[j]
				append(&comp, i32(j))
			}
		}
		if len(comp) < WIDE_MIN do continue
		c := sum / f32(len(comp))
		l := i32(len(mean))
		append(&mean, c); append(&area, len(comp))
		for q in comp { label[q] = l; ref[q] = q }
		for q in comp do for v in -1 ..= 1 do for u in -1 ..= 1 {
			j := int(q) + v * W + u
			if label[j] == l || int(ref[j]) == j || linalg.length(img[j] - c) > linalg.length(img[j] - img[ref[j]]) do continue
			label[j] = l; ref[j] = q
		}
	}
}

fit_mark :: proc(px: []i32, cov: []f32, color: V3, strength: f32) -> bool {
	s: f32 = 0
	c: V2
	for q, k in px {s += cov[k]; c += V2{f32(int(q) % W) + 0.5, f32(int(q) / W) + 0.5} * cov[k]}
	if s < 0.8 do return true
	c /= s
	xx, xy, yy: f32
	for q, k in px {
		d := V2{f32(int(q) % W) + 0.5, f32(int(q) / W) + 0.5} - c
		xx += d.x * d.x * cov[k]; xy += d.x * d.y * cov[k]; yy += d.y * d.y * cov[k]
	}
	xx /= s; xy /= s; yy /= s
	ang := 0.5 * math.atan2(2 * xy, xx - yy)
	ax := V2{math.cos(ang), math.sin(ang)}
	up := V2{-ax.y, ax.x}
	l1 := ax.x * ax.x * xx + 2 * ax.x * ax.y * xy + ax.y * ax.y * yy
	l2 := max(xx + yy - l1, 0.02)
	ratio := math.sqrt(l1 / l2)
	if ratio < 2.4 {
		if s > 90 do return false
		if strength < 420 do return true
		r2 := math.sqrt(s / math.PI / ratio)
		append(&strokes, Stroke{ellipse = true, color = color, c = c, ax = ax, r = {r2 * ratio, r2}})
		return true
	}
	lo, hi: f32 = 1e9, -1e9
	for q in px {
		t := linalg.dot(V2{f32(int(q) % W) + 0.5, f32(int(q) / W) + 0.5} - c, ax)
		lo = min(lo, t); hi = max(hi, t)
	}
	bins := max(3, int((hi - lo) / 2.5) + 1)
	m := make([]f32, bins, context.temp_allocator)
	o := make([]f32, bins, context.temp_allocator)
	o2 := make([]f32, bins, context.temp_allocator)
	size := (hi - lo + 1) / f32(bins)
	for q, k in px {
		d := V2{f32(int(q) % W) + 0.5, f32(int(q) / W) + 0.5} - c
		f := (linalg.dot(d, ax) - lo + 0.5) / size - 0.5
		u := linalg.dot(d, up)
		b := clamp(int(math.floor(f)), 0, bins - 1)
		g := clamp(f - f32(b), 0, 1)
		for e in 0 ..< 2 {
			bb := min(b + e, bins - 1)
			h := cov[k] * (e == 0 ? 1 - g : g)
			m[bb] += h; o[bb] += h * u; o2[bb] += h * u * u
		}
	}
	bad := 0
	for b in 0 ..< bins {
		if m[b] < 0.05 do continue
		mu := o[b] / m[b]
		sd := math.sqrt(max(o2[b] / m[b] - mu * mu, 0))
		if sd > 0.3 * m[b] / size + 1.1 do bad += 1
	}
	if bad * 4 > bins do return s <= 12
	pts: [dynamic]V2
	wid: [dynamic]f32
	for b in 0 ..< bins {
		if m[b] < 0.05 do continue
		append(&pts, c + ax * (lo - 0.5 + (f32(b) + 0.5) * size) + up * (o[b] / m[b]))
		append(&wid, m[b] / size)
	}
	if len(pts) < 2 do return true
	append(&strokes, Stroke{color = color, pts = pts[:], wid = wid[:]})
	return true
}

find_marks :: proc() {
	odd := make([]f32, W * H)
	for y in 0 ..< H do for x in 0 ..< W {
		i := y * W + x
		if int(ref[i]) != i do odd[i] = strangeness(x, y)
	}
	seen := make([]bool, W * H)
	comp: [dynamic]i32
	cov: [dynamic]f32
	for s in 0 ..< W * H {
		if seen[s] || odd[s] < STRANGE do continue
		clear(&comp); clear(&cov)
		append(&comp, i32(s)); seen[s] = true
		strong := 0
		for k := 0; k < len(comp); k += 1 {
			q := int(comp[k])
			if odd[q] < STRANGE do continue
			strong += 1
			x, y := q % W, q / W
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				u, v := x + dx, y + dy
				if u < 0 || v < 0 || u >= W || v >= H do continue
				j := v * W + u
				if seen[j] || odd[j] < 7 do continue
				seen[j] = true
				append(&comp, i32(j))
			}
		}
		if strong < 2 do continue
		top: f32 = 0
		for q in comp do top = max(top, odd[q])
		color: V3
		n: f32 = 0
		for q in comp do if odd[q] > top * 0.8 {color += img[q]; n += 1}
		color /= n
		mass: f32 = 0
		for q in comp {
			b := img[ref[q]]
			d := color - b
			t := clamp(linalg.dot(img[q] - b, d) / max(linalg.dot(d, d), 1), 0, 1)
			append(&cov, t)
			mass += t * linalg.length(d)
		}
		if mass < 90 do continue
		if fit_mark(comp[:], cov[:], color, mass) do continue
		l := i32(len(mean))
		append(&mean, color); append(&area, 0)
		for q, k in comp do if cov[k] > 0.5 {label[q] = l; ref[q] = q}
	}
}

merge_regions :: proc(alike, speck: f32) {
	for _ in 0 ..< 6 {
		n := len(mean)
		p := make([]i32, n)
		for i in 0 ..< n do p[i] = i32(i)
		ls := make([]V3, n)
		for m, i in mean do ls[i] = lab(m)
		best := make([]i32, n)
		gap := make([]f32, n)
		slice.fill(best, -1)
		slice.fill(gap, 1e9)
		see :: proc(a, b: i32, ls: []V3, best: []i32, gap: []f32) {
			if a == b do return
			d := linalg.length(ls[a] - ls[b])
			if d < gap[a] {gap[a] = d; best[a] = b}
			if d < gap[b] {gap[b] = d; best[b] = a}
		}
		for y in 0 ..< H do for x in 0 ..< W {
			i := y * W + x
			if x > 0 do see(label[i], label[i - 1], ls, best, gap)
			if y > 0 do see(label[i], label[i - W], ls, best, gap)
		}
		joined := 0
		for i in 0 ..< n {
			if best[i] < 0 || area[i] == 0 do continue
			if area[best[i]] < area[i] do continue
			if gap[i] < alike || f32(area[i]) * gap[i] < speck {
				a, b := find(p, i32(i)), find(p, best[i])
				if a != b {p[a] = b; joined += 1}
			}
		}
		for &l in label do l = find(p, l)
		measure_regions()
		if joined == 0 do break
	}
}

/** Gives a stray one-pixel tooth of one colour back to its neighbours when it is only their blur. */
file_teeth :: proc() {
	for _ in 0 ..< TEETH do for y in 1 ..< H - 1 do for x in 1 ..< W - 1 {
		i := y * W + x
		own := label[i]
		same := 0
		for d in ([4]int{-1, 1, -W, W}) do if label[i + d] == own do same += 1
		if same > 1 || int(ref[i]) == i do continue
		near: [8]i32
		n := 0
		for v in -1 ..= 1 do for u in -1 ..= 1 {
			l := label[i + v * W + u]
			if l == own do continue
			if _, old := slice.linear_search(near[:n], l); !old { near[n] = l; n += 1 }
		}
		best: f32 = TOOTH
		into: i32 = -1
		for a in near[:n] do for b in near[:n] {
			d := mean[b] - mean[a]
			t := clamp(linalg.dot(img[i] - mean[a], d) / max(linalg.dot(d, d), 1), 0, 1)
			off := linalg.length(img[i] - mean[a] - d * t)
			if t <= 0.5 && off < best { best = off; into = a }
		}
		if into < 0 do continue
		beside := false
		for d in ([4]int{-1, 1, -W, W}) do beside ||= label[i + d] == into
		if beside do label[i] = into
	}
	measure_regions()
}

/** The whole painting in CIELAB; each colour is worked out once while it stays in the table. */
picture_lab :: proc() -> []V3 {
	SLOTS :: 1 << 16
	Known :: struct { key: u32, tone: V3 }
	known := make([]Known, SLOTS)
	out := make([]V3, W * H)
	for c, i in img {
		key := (u32(c.x) << 16 | u32(c.y) << 8 | u32(c.z)) + 1
		k := &known[(key * 2654435761) >> 16]
		if k.key != key do k^ = {key, lab(c)}
		out[i] = k.tone
	}
	return out
}

split_fades :: proc() {
	tones := picture_lab()
	far := make([]bool, W * H)
	core := make([]bool, W * H)
	for _ in 0 ..< 5 {
		middle := make([]V3, len(mean))
		for m, l in mean do middle[l] = lab(m)
		for t, i in tones do far[i] = linalg.length(t - middle[label[i]]) > FADE
		slice.fill(core, false)
		for y in 1 ..< H - 1 do for x in 1 ..< W - 1 {
			i := y * W + x
			if !far[i] do continue
			all := true
			for v in -1 ..= 1 do for u in -1 ..= 1 do all &&= far[i + v * W + u] && label[i + v * W + u] == label[i]
			core[i] = all
		}
		found := false
		comp: [dynamic]int
		for s in 0 ..< W * H {
			if !core[s] do continue
			clear(&comp); append(&comp, s); core[s] = false
			for k := 0; k < len(comp); k += 1 do for d in ([4]int{-1, 1, -W, W}) {
				j := comp[k] + d
				if !core[j] || label[j] != label[s] do continue
				core[j] = false
				append(&comp, j)
			}
			own := label[s]
			if len(comp) < FADE_MIN || own == label[4 * W + 4] do continue
			found = true
			tint: V3
			for q in comp do tint += img[q] / f32(len(comp))
			l := i32(len(mean))
			append(&mean, tint); append(&area, 0)
			for q in comp { label[q] = l; ref[q] = i32(q) }
			for k := 0; k < len(comp); k += 1 do for d in ([4]int{-1, 1, -W, W}) {
				j := comp[k] + d
				if j < 0 || j >= W * H || label[j] != own || linalg.length(img[j] - tint) > linalg.length(img[j] - mean[own]) do continue
				label[j] = l; core[j] = false
				append(&comp, j)
			}
			solid :: proc(i: int, own: i32) -> bool {
				for v in -1 ..= 1 do for u in -1 ..= 1 {
					all := true
					for y in -1 ..= 1 do for x in -1 ..= 1 do all &&= at(i % W + u + x, i / W + v + y) == own
					if all do return true
				}
				return false
			}
			tone := lab(tint)
			for k := 0; k < len(comp); k += 1 do for d in ([4]int{-1, 1, -W, W}) {
				j := comp[k] + d
				if j < 0 || j >= W * H || label[j] != own || linalg.length(tones[j] - tone) > 2 * FADE || solid(j, own) do continue
				label[j] = l; core[j] = false
				append(&comp, j)
			}
		}
		if !found do return
		measure_regions()
		merge_regions(ALIKE, SPECK)
	}
}

HOLE, HOLE_KEYED, HOLE_LIKE :: 500, 100, 1.5
/** Paper seen through the object: painted the paper's own flat colour and closed in all round. */
is_hole :: proc(l: int) -> bool { return i32(l) != backdrop && area[l] > (lab(mean[backdrop]).y < -60 ? HOLE_KEYED : HOLE) && linalg.length(lab(mean[l]) - lab(mean[backdrop])) < HOLE_LIKE }

backdrop: i32
find_backdrop :: proc() {
	backdrop = label[4 * W + 4]
	own := lab(mean[backdrop])
	like := make([]bool, len(mean))
	for m, l in mean do like[l] = area[l] > 0 && linalg.length(lab(m) - own) < 3
	for changed := true; changed; {
		changed = false
		for y in 0 ..< H do for x in 0 ..< W {
			i := y * W + x
			l := label[i]
			if l == backdrop || !like[l] do continue
			if x == 0 || y == 0 || x == W - 1 || y == H - 1 || label[i - 1] == backdrop || label[i + 1] == backdrop || label[i - W] == backdrop || label[i + W] == backdrop {
				for &q in label do if q == l do q = backdrop
				changed = true
			}
		}
	}
	measure_regions()
}

drop_halo :: proc() {
	own := lab(mean[backdrop])
	#reverse for s, i in strokes {
		c := s.ellipse ? s.c : s.pts[len(s.pts) / 2]
		if at(int(c.x), int(c.y)) == backdrop && linalg.length(lab(s.color) - own) < 20 do ordered_remove(&strokes, i)
	}
}

at :: proc(x, y: int) -> i32 {
	if x < 0 || y < 0 || x >= W || y >= H do return -1
	return label[y * W + x]
}

crossing :: proc(px, py, qx, qy: int) -> V2 {
	mid := V2{f32(px + qx) * 0.5 + 0.5, f32(py + qy) * 0.5 + 0.5}
	lp, lq := at(px, py), at(qx, qy)
	if lp < 0 || lq < 0 do return mid
	dx, dy := qx - px, qy - py
	p, q := py * W + px, qy * W + qx
	way := V2{f32(dx), f32(dy)}
	a, b := img[ref[p]], img[ref[q]]
	if linalg.length(a - mean[lp]) > 25 do a = mean[lp]
	if linalg.length(b - mean[lq]) > 25 do b = mean[lq]
	d := b - a
	dd := linalg.dot(d, d)
	if dd < 500 {
		d = mean[lq] - mean[lp]
		dd = linalg.dot(d, d)
		if dd < 20 do return mid
		tp, tq := linalg.dot(img[p] - mean[lp], d) / dd, linalg.dot(img[q] - mean[lp], d) / dd
		if tq - tp < 0.05 do return mid
		return mid + way * clamp((0.5 - tp) / (tq - tp) - 0.5, -0.5, 0.5)
	}
	total: f32
	for k in 0 ..< 3 {
		x, y := px - dx * k, py - dy * k
		if at(x, y) != lp do break
		total -= clamp(linalg.dot(img[y * W + x] - a, d) / dd, 0, 1)
	}
	for k in 0 ..< 3 {
		x, y := qx + dx * k, qy + dy * k
		if at(x, y) != lq do break
		total += 1 - clamp(linalg.dot(img[y * W + x] - a, d) / dd, 0, 1)
	}
	return mid + way * clamp(total, -0.9, 0.9)
}

node_pos: map[int]V2

trace :: proc() {
	N := W + 1
	DX := [4]int{1, 0, -1, 0}
	DY := [4]int{0, 1, 0, -1}
	sides :: proc(x, y, d: int) -> (lx, ly, rx, ry: int) {
		switch d {
		case 0: return x, y - 1, x, y
		case 1: return x, y, x - 1, y
		case 2: return x - 1, y, x - 1, y - 1
		}
		return x - 1, y - 1, x, y - 1
	}
	open := make([][4]bool, N * (H + 1))
	deg := make([]u8, N * (H + 1))
	for y in 0 ..= H do for x in 0 ..= W do for d in 0 ..< 4 {
		if x + DX[d] < 0 || x + DX[d] > W || y + DY[d] < 0 || y + DY[d] > H do continue
		lx, ly, rx, ry := sides(x, y, d)
		if at(lx, ly) != at(rx, ry) {open[y * N + x][d] = true; deg[y * N + x] += 1}
	}
	walk :: proc(x0, y0, d0, N: int, open: [][4]bool, deg: []u8, DX, DY: [4]int) {
		ch: Chain
		x, y, d := x0, y0, d0
		lx, ly, rx, ry := sides(x, y, d)
		ch.left, ch.right = at(lx, ly), at(rx, ry)
		ch.a = y * N + x
		for {
			lx, ly, rx, ry = sides(x, y, d)
			append(&ch.pts, crossing(lx, ly, rx, ry))
			open[y * N + x][d] = false
			x += DX[d]; y += DY[d]
			open[y * N + x][(d + 2) & 3] = false
			n := y * N + x
			if n == ch.a || deg[n] != 2 do break
			for e in 0 ..< 4 do if open[n][e] {d = e; break}
		}
		ch.b = y * N + x
		append(&chains, ch)
	}
	for y in 0 ..= H do for x in 0 ..= W do if deg[y * N + x] > 2 {
		for d in 0 ..< 4 do if open[y * N + x][d] do walk(x, y, d, N, open, deg, DX, DY)
	}
	for y in 0 ..= H do for x in 0 ..= W do if deg[y * N + x] == 2 {
		for d in 0 ..< 4 do if open[y * N + x][d] do walk(x, y, d, N, open, deg, DX, DY)
	}
	cnt := make(map[int]f32)
	for ch in chains {
		if deg[ch.a] == 2 do continue
		node_pos[ch.a] = node_pos[ch.a] + ch.pts[0]; cnt[ch.a] = cnt[ch.a] + 1
		node_pos[ch.b] = node_pos[ch.b] + ch.pts[len(ch.pts) - 1]; cnt[ch.b] = cnt[ch.b] + 1
	}
	for k, &v in node_pos {
		x, y := k % N, k / N
		if x == 0 || y == 0 || x == W || y == H {v = {f32(x), f32(y)}; continue}
		v /= cnt[k]
	}
	for &ch in chains {
		if deg[ch.a] == 2 {
			append(&ch.pts, ch.pts[0])
		} else {
			inject_at(&ch.pts, 0, node_pos[ch.a])
			append(&ch.pts, node_pos[ch.b])
		}
	}
}

hermite :: proc(before, a, b, after: Dot) -> (ta, tb: V2) {
	v := b.p - a.p
	long := linalg.length(v)
	pull :: proc(prev, next: V2, long: f32) -> V2 { t := (next - prev) * 0.5; l := linalg.length(t); return l > long * 1.15 ? t * (long * 1.15 / l) : t }
	return a.sharp ? v : pull(before.p, b.p, long), b.sharp ? v : pull(a.p, after.p, long)
}

span_off :: proc(on: []int, s: int, closed: bool, p: []V2, kind: []u8) -> (worst: f32, where_: int) {
	dot :: proc(on: []int, k: int, closed: bool, p: []V2, kind: []u8) -> Dot {
		m := len(on)
		i := on[closed ? (k + m) % m : clamp(k, 0, m - 1)]
		return {p[i], kind[i] == 2}
	}
	n := len(p)
	i0, i1 := on[s], on[(s + 1) % len(on)]
	if i1 <= i0 do i1 += n
	if i1 - i0 < 3 do return
	a, b := dot(on, s, closed, p, kind), dot(on, s + 1, closed, p, kind)
	ta, tb := hermite(dot(on, s - 1, closed, p, kind), a, b, dot(on, s + 2, closed, p, kind))
	line: [13]V2
	for j in 0 ..= 12 {
		t := f32(j) / 12
		t2, t3 := t * t, t * t * t
		line[j] = a.p * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b.p * (3 * t2 - 2 * t3) + tb * (t3 - t2)
	}
	for i in i0 + 1 ..< i1 {
		c := p[i % n]
		near: f32 = 1e9
		for j in 0 ..< 12 {
			v := line[j + 1] - line[j]
			e := c - line[j]
			e -= v * clamp(linalg.dot(e, v) / max(linalg.dot(v, v), 1e-9), 0, 1)
			near = min(near, linalg.dot(e, e))
		}
		if near > worst { worst = near; where_ = i }
	}
	return math.sqrt(worst), where_
}

wide_turn :: proc(p: []V2, i, n: int, closed: bool) -> f32 {
	r := closed ? min(9, n / 4) : min(9, i, n - 1 - i)
	if r < 5 do return 2
	g :: proc(p: []V2, i, n: int, closed: bool) -> V2 { return p[closed ? (i + n) % n : clamp(i, 0, n - 1)] }
	return 1 - linalg.dot(linalg.normalize0(g(p, i - 2, n, closed) - g(p, i - r, n, closed)), linalg.normalize0(g(p, i + r, n, closed) - g(p, i + 2, n, closed)))
}

fit_chain :: proc(ch: ^Chain) {
	raw := ch.pts[:]
	slack: f32 = LOOSE
	if ch.left >= 0 && ch.right >= 0 do slack = clamp(SEEN / linalg.length(lab(mean[ch.left]) - lab(mean[ch.right])), TIGHT, LOOSE)
	n := len(raw)
	closed := ch.a == ch.b && linalg.length(raw[0] - raw[n - 1]) < 1e-4
	if closed do n -= 1
	p := make([]V2, n)
	get :: proc(q: []V2, i, n: int, closed: bool) -> V2 { return q[closed ? (i + n) % n : clamp(i, 0, n - 1)] }
	for i in 0 ..< n do p[i] = (get(raw, i - 1, n, closed) + raw[i] * 2 + get(raw, i + 1, n, closed)) / 4
	if !closed { p[0] = raw[0]; p[n - 1] = raw[n - 1] }
	turn := make([]f32, n)
	for i in 0 ..< n {
		r := closed ? min(4, n / 4) : min(4, i, n - 1 - i)
		if r < 2 do continue
		turn[i] = 1 - linalg.dot(linalg.normalize0(p[i] - get(p, i - r, n, closed)), linalg.normalize0(get(p, i + r, n, closed) - p[i]))
	}
	kind := make([]u8, n)
	corners := 0
	for i in 0 ..< n {
		if turn[i] < CORNER do continue
		top := true
		for k in -3 ..= 3 {
			j := closed ? (i + k + n) % n : clamp(i + k, 0, n - 1)
			if turn[j] > turn[i] || (turn[j] == turn[i] && j < i) { top = false; break }
		}
		if top && wide_turn(p, i, n, closed) > JOG { p[i] = raw[i]; kind[i] = 2; corners += 1 }
	}
	if closed {
		if corners < 2 do for k in 0 ..< 5 do if kind[k * n / 5] == 0 do kind[k * n / 5] = 1
	} else { kind[0] = 2; kind[n - 1] = 2 }
	q := make([]V2, n)
	for _ in 0 ..< SMOOTH {
		copy(q, p)
		for i in 0 ..< n do if kind[i] != 2 do p[i] = (get(q, i - 1, n, closed) + q[i] * 2 + get(q, i + 1, n, closed)) / 4
	}
	on := make([dynamic]int)
	for _ in 0 ..< 40 {
		clear(&on)
		for k, i in kind do if k > 0 do append(&on, i)
		m := len(on)
		added := false
		for s in 0 ..< (closed ? m : m - 1) {
			off, at_ := span_off(on[:], s, closed, p, kind)
			if off < slack do continue
			i0, i1 := on[s], on[(s + 1) % m]
			if i1 <= i0 do i1 += n
			f := f32(at_ - i0) / f32(i1 - i0)
			if f < 0.2 || f > 0.8 do at_ = (i0 + i1) / 2
			kind[at_ % n] = 1
			added = true
		}
		if !added do break
	}
	for k := 0; k < len(on) && len(on) > 3; {
		i := on[k]
		if kind[i] == 2 { k += 1; continue }
		ordered_remove(&on, k)
		worst: f32
		for s in k - 2 ..= k do if closed || (s >= 0 && s < len(on) - 1) {
			off, _ := span_off(on[:], (s + len(on)) % len(on), closed, p, kind)
			worst = max(worst, off)
		}
		if worst > slack { inject_at(&on, k, i); k += 1 }
	}
	ch.dots = make([]Dot, len(on))
	for i, k in on do ch.dots[k] = {p[i], kind[i] == 2}
	ch.reach = make([]f32, len(on))
	slice.fill(ch.reach, UNDER)
}

Ink :: struct { color: V3, share: f32, word: string }
inks: [dynamic]Ink
ink_of: []int

choose_colours :: proc() {
	order := make([]int, len(mean))
	for &o, i in order do o = i
	context.user_ptr = &area
	slice.sort_by(order, proc(a, b: int) -> bool { ar := (^[dynamic]int)(context.user_ptr); return ar[a] > ar[b] })
	ink_of = make([]int, len(mean))
	for near: f32 = 4; ; near += 0.5 {
		clear(&inks)
		pick :: proc(c: V3, w, near: f32) -> int {
			l := lab(c)
			b, bd := -1, near
			for q, k in inks { d := linalg.length(lab(q.color) - l); if d < bd { bd = d; b = k } }
			if b < 0 { b = len(inks); append(&inks, Ink{color = c}) }
			q := &inks[b]
			q.color = (q.color * q.share + c * w) / (q.share + w)
			q.share += w
			return b
		}
		for o in order do if area[o] > 0 && i32(o) != backdrop do ink_of[o] = pick(mean[o], f32(area[o]), near)
		for &s in strokes do s.ink = pick(s.color, 1, near)
		if len(inks) <= COLOURS_MOST do return
	}
}

Eye :: struct { at, size: V2, turn: f32, hull: []V2, wide, exact: bool }
eyes: [dynamic]Eye

read_eyes :: proc(path: string) {
	pair :: proc(t: string) -> (v: V2) {
		c := strings.split(t, ",")
		if len(c) == 2 { v.x = strconv.parse_f32(c[0]) or_else 0; v.y = strconv.parse_f32(c[1]) or_else 0 }
		return
	}
	text, err := os.read_entire_file(path, context.allocator)
	if err != nil do return
	for l in strings.split_lines(string(text)) {
		w := strings.fields(l)
		if len(w) >= 3 && w[0] == "lid" {
			at, size := pair(w[1]), pair(w[2])
			turn := len(w) > 3 ? strconv.parse_f32(w[3]) or_else 0 : 0
			near := -1
			for e, k in eyes do if e.size == 0 && (near < 0 || linalg.length(e.at - at) < linalg.length(eyes[near].at - at)) do near = k
			if near < 0 { near = len(eyes); append(&eyes, Eye{}) }
			eyes[near].at = at; eyes[near].size = size; eyes[near].turn = math.to_radians(turn); eyes[near].exact = w[len(w) - 1] == "exact"
		}
		if len(w) < 2 || w[0] != "eye" do continue
		_, wide := slice.linear_search(w, "wide")
		for q in w[1:] {
			if strings.contains(q, ",") do append(&eyes, Eye{at = pair(q), wide = wide})
		}
	}
}

hull_of :: proc(pts: []V2) -> []V2 {
	if len(pts) == 0 do return nil
	slice.sort_by(pts, proc(a, b: V2) -> bool { return a.x < b.x || (a.x == b.x && a.y < b.y) })
	out := make([dynamic]V2)
	for pass in 0 ..< 2 {
		base := len(out) + 1
		for i in 0 ..< len(pts) {
			p := pass == 0 ? pts[i] : pts[len(pts) - 1 - i]
			for len(out) > base {
				a, b := out[len(out) - 2], out[len(out) - 1]
				if linalg.cross(b - a, p - b) > 0 do break
				pop(&out)
			}
			append(&out, p)
		}
		pop(&out)
	}
	return out[:]
}

size_of :: proc(h: []V2) -> (a: f32) { for p, i in h do a += linalg.cross(p, h[(i + 1) % len(h)]) / 2; return }

inside :: proc(h: []V2, p: V2) -> bool {
	for q, i in h do if linalg.cross(h[(i + 1) % len(h)] - q, p - q) < 0 do return false
	return len(h) > 2
}

eye_round :: proc(e: Eye, deep: []f32, most: f32) -> []V2 {
	seen := make([]bool, W * H, context.temp_allocator)
	comp := make([dynamic]int, context.temp_allocator)
	for r in 0 ..< 13 {
		from := -1
		near: f32 = 60
		for y in max(int(e.at.y) - 60, 0) ..< min(int(e.at.y) + 60, H) do for x in max(int(e.at.x) - 60, 0) ..< min(int(e.at.x) + 60, W) {
			if deep[y * W + x] <= f32(r) do continue
			d := linalg.length(V2{f32(x), f32(y)} + 0.5 - e.at)
			if d < near { near = d; from = y * W + x }
		}
		if from < 0 do return nil
		for i in comp do seen[i] = false
		clear(&comp)
		append(&comp, from)
		seen[from] = true
		for k := 0; k < len(comp) && f32(len(comp)) < most; k += 1 {
			i := comp[k]
			x, y := i % W, i / W
			if x == 0 || y == 0 || x == W - 1 || y == H - 1 do continue
			for j in ([4]int{i - 1, i + 1, i - W, i + W}) do if !seen[j] && deep[j] > f32(r) { seen[j] = true; append(&comp, j) }
		}
		if f32(len(comp)) >= most do continue
		pts := make([dynamic]V2, context.temp_allocator)
		for i in comp {
			c := V2{f32(i % W), f32(i / W)} + 0.5
			if r == 0 { append(&pts, c); continue }
			if seen[i - 1] && seen[i + 1] && seen[i - W] && seen[i + W] do continue
			for k in 0 ..< 12 do append(&pts, c + V2{math.cos(f32(k) * math.TAU / 12), math.sin(f32(k) * math.TAU / 12)} * f32(r))
		}
		h := hull_of(pts[:])
		if len(h) < 3 do return nil
		if size_of(h) > most do continue
		if size_of(h) < 60 do return nil
		for o in eyes do if o.at != e.at && inside(h, o.at) do return nil
		return h
	}
	return nil
}

ring_round :: proc(e: Eye, deep: []f32, most: f32) -> (best: []V2) {
	REACH :: 90
	x0, x1 := max(int(e.at.x) - REACH, 1), min(int(e.at.x) + REACH, W - 2)
	y0, y1 := max(int(e.at.y) - REACH, 1), min(int(e.at.y) + REACH, H - 2)
	for r in 0 ..< 4 {
		seen := make([]bool, W * H, context.temp_allocator)
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			if seen[y * W + x] || deep[y * W + x] <= f32(r) do continue
			comp := make([dynamic]int, context.temp_allocator)
			append(&comp, y * W + x)
			seen[y * W + x] = true
			edge := false
			for k := 0; k < len(comp); k += 1 {
				i := comp[k]
				if i % W <= x0 || i % W >= x1 || i / W <= y0 || i / W >= y1 { edge = true; continue }
				for j in ([4]int{i - 1, i + 1, i - W, i + W}) do if !seen[j] && deep[j] > f32(r) { seen[j] = true; append(&comp, j) }
			}
			if edge || f32(len(comp)) > most do continue
			pts := make([dynamic]V2, context.temp_allocator)
			for i in comp do for k in 0 ..< 8 do append(&pts, V2{f32(i % W), f32(i / W)} + 0.5 + V2{math.cos(f32(k) * math.TAU / 8), math.sin(f32(k) * math.TAU / 8)} * f32(r))
			h := hull_of(pts[:])
			if size_of(h) < 60 || size_of(h) > most || size_of(h) < size_of(best) || !inside(h, e.at) do continue
			crowded := false
			for o in eyes do if o.at != e.at && inside(h, o.at) do crowded = true
			if !crowded do best = h
		}
		if best != nil do return
	}
	return
}

grow_lid :: proc(first: []V2, body, turn: f32) -> []V2 {
	Part :: struct { pts: []V2, gap: f32 }
	h := first
	mid: V2
	for p in h do mid += p / f32(len(h))
	r := math.sqrt(size_of(h) / math.PI)
	reach := 2.3 * r + 4
	x0, x1 := max(int(mid.x - reach) - 1, 1), min(int(mid.x + reach) + 1, W - 2)
	y0, y1 := max(int(mid.y - reach) - 1, 1), min(int(mid.y + reach) + 1, H - 2)
	if x1 <= x0 || y1 <= y0 do return h
	wide := x1 - x0 + 1
	skin := make([]bool, wide * (y1 - y0 + 1), context.temp_allocator)
	parts := make([dynamic]Part, context.temp_allocator)
	for pass in 0 ..< 2 {
		seen := make([]bool, len(skin), context.temp_allocator)
		counts :: proc(pass: int, c: V3) -> bool { l := lab(c); return pass == 0 ? l.x >= 32 : l.x > 72 && linalg.length(l.yz) < 16 }
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			at := (y - y0) * wide + x - x0
			if seen[at] || !counts(pass, img[y * W + x]) do continue
			comp := make([dynamic][2]int, context.temp_allocator)
			append(&comp, [2]int{x, y})
			seen[at] = true
			out := false
			for k := 0; k < len(comp); k += 1 {
				c := comp[k]
				if linalg.length(V2{f32(c.x), f32(c.y)} + 0.5 - mid) > reach { out = true }
				for w in ([4][2]int{{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) {
					q := c + w
					if q.x < x0 || q.x > x1 || q.y < y0 || q.y > y1 { out = true; continue }
					j := (q.y - y0) * wide + q.x - x0
					if seen[j] || !counts(pass, img[q.y * W + q.x]) do continue
					seen[j] = true
					append(&comp, q)
				}
			}
			if out || f32(len(comp)) > 0.9 * size_of(first) {
				if pass == 0 do for c in comp do skin[(c.y - y0) * wide + c.x - x0] = true
				continue
			}
			if len(comp) < 4 do continue
			tint: V3
			held := 0
			for c in comp {
				tint += lab(img[c.y * W + c.x]) / f32(len(comp))
				if inside(first, V2{f32(c.x), f32(c.y)} + 0.5) do held += 1
			}
			off := abs(math.mod(math.atan2(tint.z, tint.y) - turn + 3 * math.PI, 2 * math.PI) - math.PI)
			if held * 2 < len(comp) && linalg.length(tint.yz) >= 16 && off > 0.3 {
				if pass == 0 do for c in comp do skin[(c.y - y0) * wide + c.x - x0] = true
				continue
			}
			pts := make([]V2, len(comp) * 4, context.temp_allocator)
			for c, k in comp do for w, j in ([4]V2{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) do pts[k * 4 + j] = V2{f32(c.x), f32(c.y)} + w
			if pass == 1 do for c in comp do skin[(c.y - y0) * wide + c.x - x0] = false
			append(&parts, Part{pts = pts})
		}
	}
	over :: proc(h: []V2, skin: []bool, x0, y0, wide: int) -> (n: f32) {
		for s, i in skin do if s && inside(h, V2{f32(x0 + i % wide), f32(y0 + i / wide)} + 0.5) do n += 1
		return
	}
	was := over(h, skin, x0, y0, wide)
	for &q in parts {
		q.gap = 1e9
		for p in q.pts do for a, i in h {
			b := h[(i + 1) % len(h)]
			t := clamp(linalg.dot(p - a, b - a) / max(linalg.dot(b - a, b - a), 1e-6), 0, 1)
			q.gap = min(q.gap, linalg.length(p - a - (b - a) * t))
		}
	}
	slice.sort_by(parts[:], proc(a, b: Part) -> bool { return a.gap < b.gap })
	for q in parts {
		if q.gap > 0.45 * r + 1 do continue
		both := make([dynamic]V2, context.temp_allocator)
		append(&both, ..h)
		append(&both, ..q.pts)
		n := hull_of(both[:])
		if size_of(n) > 2.4 * size_of(first) || size_of(n) > body * 0.045 || over(n, skin, x0, y0, wide) - was > 0.02 * size_of(n) do continue
		crowded := false
		for o in eyes do if !inside(first, o.at) && inside(n, o.at) do crowded = true
		if !crowded do h = n
	}
	return h
}

find_eyes :: proc() {
	hue :: proc(c: V3) -> (rich, turn: f32) { l := lab(c); return linalg.length(l.yz), math.atan2(l.z, l.y) }
	far := make([]f32, len(mean))
	deep := make([]f32, W * H)
	body: f32
	for l, i in label { if l != backdrop do body += 1; if l != backdrop && lab(mean[l]).x > 20 do deep[i] = 1e6 }
	for y in 1 ..< H - 1 do for x in 1 ..< W - 1 { i := y * W + x; deep[i] = min(deep[i], deep[i - 1] + 1, deep[i - W] + 1, deep[i - W - 1] + 1.4, deep[i - W + 1] + 1.4) }
	for y := H - 2; y > 0; y -= 1 do for x := W - 2; x > 0; x -= 1 { i := y * W + x; deep[i] = min(deep[i], deep[i + 1] + 1, deep[i + W] + 1, deep[i + W + 1] + 1.4, deep[i + W - 1] + 1.4) }
	for &e in eyes {
		x, y := int(e.at.x), int(e.at.y)
		own := label[y * W + x]
		rich, turn := hue(mean[own])
		for v in max(y - NEAR_EYE, 0) ..= min(y + NEAR_EYE, H - 1) do for u in max(x - NEAR_EYE, 0) ..= min(x + NEAR_EYE, W - 1) {
			if r, t := hue(mean[label[v * W + u]]); r > rich { own = label[v * W + u]; rich = r; turn = t }
		}
		reach := math.sqrt(f32(area[own])) * 1.6 + 5
		slice.fill(far, 0)
		for l, i in label do far[l] = max(far[l], linalg.length(V2{f32(i % W), f32(i / W)} - e.at))
		pts := make([dynamic]V2)
		x0, x1, y0, y1 := max(int(f32(x) - reach), 0), min(int(f32(x) + reach), W - 1), max(int(f32(y) - reach), 0), min(int(f32(y) + reach), H - 1)
		for v in y0 ..= y1 do for u in x0 ..= x1 {
			l := label[v * W + u]
			r, t := hue(mean[l])
			d := abs(math.mod(t - turn + 3 * math.PI, 2 * math.PI) - math.PI)
			iris := l == own || (far[l] <= reach && r >= 15 && r >= rich * 0.3 && d < 0.45)
			spark := far[l] <= reach && lab(mean[l]).x > 80 && f32(v) < e.at.y
			if !iris && !spark do continue
			append(&pts, V2{f32(u), f32(v)}, V2{f32(u + 1), f32(v)}, V2{f32(u), f32(v + 1)}, V2{f32(u + 1), f32(v + 1)})
			if iris do inks[ink_of[l]].word = "iris"
		}
		h := eye_round(e, deep, body * (e.wide ? 0.12 : 0.045))
		round_eye, iris := size_of(h), hull_of(pts[:])
		if h == nil || (round_eye > body * 0.02 && round_eye > 5 * size_of(iris)) do h = iris
		if !e.wide && (size_of(h) < body * 0.0025 || !inside(h, e.at)) {
			ring := ring_round(e, deep, body * 0.02)
			if size_of(ring) > size_of(h) || !inside(h, e.at) && ring != nil do h = ring
		}
		if e.size != 0 {
			oval := make([dynamic]V2)
			for k in 0 ..< 24 {
				a := f32(k) * math.TAU / 24
				q := V2{math.cos(a), math.sin(a)} * e.size
				append(&oval, e.at + V2{q.x * math.cos(e.turn) - q.y * math.sin(e.turn), q.x * math.sin(e.turn) + q.y * math.cos(e.turn)})
			}
			h = oval[:]
		}
		if e.size == 0 && size_of(h) > body * (e.wide ? 0.12 : 0.045) do continue
		if !e.wide && !e.exact && len(h) > 2 do h = grow_lid(h, body, turn)
		mid: V2
		for p in h do mid += p / f32(len(h))
		out := make([dynamic]V2)
		SIDES :: 24
		for k in 0 ..< SIDES {
			way := V2{math.cos(f32(k) * math.TAU / SIDES), math.sin(f32(k) * math.TAU / SIDES)}
			far: f32
			for p, i in h {
				q := h[(i + 1) % len(h)] - p
				den := linalg.cross(way, q)
				if abs(den) < 1e-6 do continue
				t, s := linalg.cross(p - mid, q) / den, linalg.cross(p - mid, way) / den
				if t > 0 && s >= 0 && s <= 1 do far = max(far, t)
			}
			append(&out, mid + way * (far + 2))
		}
		e.hull = out[:]
	}
}

TONES := [4]string{".lit", "", ".shaded", ".dark"}

name_colours :: proc() {
	free := make([dynamic]string)
	append(&free, "coat", "pale", "paint", "tip", "lining", "wine", "leaf", "soot", "horn", "tooth", "tongue", "nose", "white")
	order := make([]int, len(inks))
	for &o, i in order do o = i
	slice.sort_by(order, proc(a, b: int) -> bool { return inks[a].share > inks[b].share })
	family :: proc(first: int, order: []int, word: string, iris: bool) {
		own := lab(inks[first].color)
		rich, turn := linalg.length(own.yz), math.atan2(own.z, own.y)
		set := make([dynamic]int)
		append(&set, first)
		for o in order {
			if o == first || len(set) == 4 || (iris ? inks[o].word != "iris" : inks[o].word != "") do continue
			l := lab(inks[o].color)
			r, t := linalg.length(l.yz), math.atan2(l.z, l.y)
			d := abs(math.mod(t - turn + 3 * math.PI, 2 * math.PI) - math.PI)
			if !iris && !(r < 9 && rich < 12 || r >= 5 && d < 0.35 && r > rich * 0.3) do continue
			append(&set, o)
		}
		slice.sort_by(set[:], proc(a, b: int) -> bool { return lab(inks[a].color).x > lab(inks[b].color).x })
		start := len(set) == 4 || (len(set) > 1 && set[0] != first) ? 0 : 1
		for o, k in set do inks[o].word = strings.concatenate({word, TONES[start + k]})
	}
	for o in order do if inks[o].word == "iris" { family(o, order, "iris", true); break }
	for o in order do if inks[o].word == "iris" do inks[o].word = ""
	for o in order {
		if inks[o].word != "" do continue
		if len(free) == 0 {
			best: f32 = 1e9
			for q in inks do if q.word != "" { d := linalg.length(lab(q.color) - lab(inks[o].color)); if d < best { best = d; inks[o].word = q.word } }
			continue
		}
		l := lab(inks[o].color)
		r, t := linalg.length(l.yz), math.to_degrees(math.atan2(l.z, l.y))
		like := free[0] == "coat" ? "coat" : 55 < t && t < 95 && r > 45 ? "horn" : -20 < t && t < 45 && r > 25 ? "tongue" : 100 < t && t < 175 && r > 25 ? "leaf" : r < 9 && l.x > 85 ? "white" : l.x < 15 ? "soot" : r < 20 ? "pale" : free[0]
		k, ok := slice.linear_search(free[:], like)
		if !ok do k = 0
		word := free[k]
		ordered_remove(&free, k)
		family(o, order, word, false)
	}
	for q, i in inks do for o in inks[:i] do if o.word == q.word && o.color != q.color { inks[i].color = o.color; break }
}

Use :: struct { chain: int, back: bool }

loops_of :: proc(uses: []Use) -> (loops: [dynamic][]Use) {
	done := make([]bool, len(uses))
	from :: proc(u: Use) -> int { return u.back ? chains[u.chain].b : chains[u.chain].a }
	to :: proc(u: Use) -> int { return u.back ? chains[u.chain].a : chains[u.chain].b }
	starts := make(map[int][dynamic]int)
	for u, k in uses { e := starts[from(u)]; append(&e, k); starts[from(u)] = e }
	for u0, k0 in uses {
		if done[k0] do continue
		loop := make([dynamic]Use)
		for k := k0; k >= 0; {
			done[k] = true
			append(&loop, uses[k])
			end := to(uses[k])
			if end == from(u0) do break
			k = -1
			for z in starts[end] do if !done[z] { k = z; break }
		}
		append(&loops, loop[:])
	}
	return
}

dots_of :: proc(loop: []Use, me: i32, rank: []int) -> []Dot {
	out := make([dynamic]Dot)
	for u in loop {
		ch := &chains[u.chain]
		n := len(ch.dots)
		other := u.back ? ch.left : ch.right
		closed := ch.a == ch.b && !(ch.dots[0].sharp && n < 2) && len(loop) == 1 && linalg.length(ch.pts[0] - ch.pts[len(ch.pts) - 1]) < 1e-4
		later := me >= 0 && other >= 0 && other != backdrop && rank[other] > rank[me]
		for i in 0 ..< (closed ? n : n - 1) {
			k := u.back ? n - 1 - i : i
			d := ch.dots[k]
			if later {
				a, b := ch.dots[closed ? (k + n - 1) % n : max(k - 1, 0)].p, ch.dots[closed ? (k + 1) % n : min(k + 1, n - 1)].p
				way := linalg.normalize0(b - a)
				side := V2{-way.y, way.x} * (u.back ? -1 : 1)
				if ch.reach[k] > 0 {
					q := d.p + side * ch.reach[k]
					l := at(int(q.x), int(q.y))
					if l >= 0 && l != me && l != backdrop && rank[l] > rank[me] do d.p = q
					else do ch.reach[k] = ch.reach[k] > 0.4 ? ch.reach[k] / 2 : 0
				}
			}
			append(&out, d)
		}
	}
	return out[:]
}

area_of :: proc(d: []Dot) -> (a: f32) { for p, i in d do a += linalg.cross(p.p, d[(i + 1) % len(d)].p) / 2; return }

stroke_ring :: proc(s: Stroke) -> []Dot {
	if s.ellipse {
		up := V2{-s.ax.y, s.ax.x}
		out := make([]Dot, 4)
		out[0] = {s.c - s.ax * s.r.x, false}; out[1] = {s.c - up * s.r.y, false}; out[2] = {s.c + s.ax * s.r.x, false}; out[3] = {s.c + up * s.r.y, false}
		return out
	}
	n := len(s.pts)
	out := make([]Dot, n * 2)
	for i in 0 ..< n {
		d := linalg.normalize0(s.pts[min(i + 1, n - 1)] - s.pts[max(i - 1, 0)])
		o := V2{-d.y, d.x} * s.wid[i] * 0.5
		out[i] = {s.pts[i] + o, false}
		out[2 * n - 1 - i] = {s.pts[i] - o, false}
	}
	return out
}

size: []f32
rank: []int
best: [][dynamic][]Use
order: [dynamic]int
rim: [dynamic]Use

arrange :: proc() {
	size = make([]f32, len(mean))
	rank = make([]int, len(mean))
	uses := make([][dynamic]Use, len(mean))
	for ch, i in chains {
		if ch.left >= 0 do append(&uses[ch.left], Use{i, false})
		if ch.right >= 0 do append(&uses[ch.right], Use{i, true})
		if ch.right == backdrop && ch.left >= 0 do append(&rim, Use{i, false})
		if ch.left == backdrop && ch.right >= 0 do append(&rim, Use{i, true})
	}
	best = make([][dynamic][]Use, len(mean))
	for u, l in uses {
		loops := loops_of(u[:])
		areas := make([]f32, len(loops))
		top := 0
		for loop, k in loops { areas[k] = area_of(dots_of(loop, -1, rank)); if abs(areas[k]) > abs(areas[top]) do top = k }
		for loop, k in loops do if k == top || (areas[k] * areas[top] > 0 && abs(areas[k]) > 1.5) do append(&best[l], loop)
		if len(loops) > 0 do size[l] = abs(areas[top])
	}
	for a, l in size do if a > 0 && i32(l) != backdrop do append(&order, l)
	context.user_ptr = &size
	slice.sort_by(order[:], proc(a, b: int) -> bool { s := (^[]f32)(context.user_ptr); return s[a] > s[b] })
	for l, k in order do rank[l] = k
}

slim :: proc(d: []Dot, word: string, half, least: f32) -> bool {
	if len(d) < 3 do return true
	if word == "white" || strings.contains(word, ".") do return false
	total, round: f32
	n := len(d)
	last := d[0].p
	for i in 0 ..< n {
		a, b := d[i], d[(i + 1) % n]
		ta, tb := hermite(d[(i + n - 1) % n], a, b, d[(i + 2) % n])
		for j in 1 ..= 6 {
			t := f32(j) / 6; t2, t3 := t * t, t * t * t
			q := a.p * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b.p * (3 * t2 - 2 * t3) + tb * (t3 - t2)
			total += linalg.cross(last, q); round += linalg.length(q - last)
			last = q
		}
	}
	return abs(total) < round * least * half
}

half_wide :: proc() -> f32 {
	x0, y0, x1, y1 := W, H, 0, 0
	for l, i in label do if l != backdrop { x, y := i % W, i / W; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
	return f32(max(x1 - x0, y1 - y0)) / 2
}

/** Whether a thin region is only the blur between two of its neighbours. */
seam :: proc(l: int, share: map[i32]int, round: int) -> bool {
	c := lab(mean[l])
	for a, long in share do for b, wide in share {
		if a >= b || a < 0 || b < 0 || long * 6 < round || wide * 6 < round do continue
		p, q := lab(mean[a]), lab(mean[b])
		d := q - p
		t := linalg.dot(c - p, d) / max(linalg.dot(d, d), 1)
		if t > 0.05 && t < 0.95 && linalg.length(c - p - d * t) < BETWEEN do return true
	}
	return false
}

blend_slivers :: proc(least: f32, turn: int) -> bool {
	half := half_wide()
	found := false
	for l in order do for loop in best[l] {
		d := dots_of(loop, i32(l), rank)
		if !slim(d, inks[ink_of[l]].word, half, least) do continue
		share := make(map[i32]int, context.temp_allocator)
		round := 0
		for u in loop {
			ch := &chains[u.chain]
			o := u.back ? ch.left : ch.right
			share[o] = share[o] + len(ch.pts); round += len(ch.pts)
		}
		into: i32 = -1
		near: f32 = 1e9
		for o, long in share {
			if o < 0 || o == backdrop || o == i32(l) do continue
			far := linalg.length(lab(mean[o]) - lab(mean[l]))
			if far > 15 && long * 5 < round do continue
			if far < near || far == near && o < into { near = far; into = o }
		}
		if into < 0 do continue
		found = true
		if near > PLAIN && turn < 3 && f32(area[l]) < f32(round) * 2 * SLIM * half && !seam(l, share, round) {
			grown := make([dynamic]int, context.temp_allocator)
			for q, i in label {
				if q != i32(l) do continue
				for j in ([2]int{i + 1, i + W}) do if j < W * H && label[j] == into do append(&grown, j)
			}
			for j in grown do label[j] = i32(l)
			break
		}
		if f32(area[l]) < f32(round) * SLIM * half {
			for &q in label do if q == i32(l) do q = into
			break
		}
		b := cover_of(d)
		for y in 0 ..< min(b.tall, H - b.y) do for x in 0 ..< min(b.wide, W - b.x) {
			q := &label[(b.y + y) * W + b.x + x]
			if cover[y * b.wide + x] > 0.3 && q^ == i32(l) do q^ = into
		}
	}
	free_all(context.temp_allocator)
	return found
}

outline_all :: proc() {
	for turn in 0 ..< 4 {
		clear(&chains); clear(&order); clear(&rim); clear(&node_pos)
		trace()
		for &c in chains do fit_chain(&c)
		arrange()
		if turn == 3 || !blend_slivers(SLIM, turn) do break
		measure_regions()
	}
	half := half_wide()
	#reverse for &s, i in strokes {
		for _ in 0 ..< 5 {
			if !slim(stroke_ring(s), inks[s.ink].word, half, SLIM) do break
			s.r *= 1.1
			for &w in s.wid do w *= 1.1
		}
		if slim(stroke_ring(s), inks[s.ink].word, half, SLIM) do ordered_remove(&strokes, i)
	}
}

cover: []f32

Box :: struct { x, y, wide, tall: int }

cover_of :: proc(d: []Dot) -> (box: Box) {
	n := len(d)
	if n < 3 do return
	line := make([dynamic]V2, context.temp_allocator)
	for i in 0 ..< n {
		a, b := d[i], d[(i + 1) % n]
		ta, tb := hermite(d[(i + n - 1) % n], a, b, d[(i + 2) % n])
		steps := clamp(int(linalg.length(b.p - a.p) / 2) + 1, 2, 24)
		for j in 0 ..< steps {
			t := f32(j) / f32(steps); t2, t3 := t * t, t * t * t
			append(&line, a.p * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b.p * (3 * t2 - 2 * t3) + tb * (t3 - t2))
		}
	}
	lo, hi := V2(1e9), V2(-1e9)
	for &q in line { q = linalg.clamp(q, V2(0), V2{f32(W), f32(H)}); lo = linalg.min(lo, q); hi = linalg.max(hi, q) }
	x0, y0 := int(lo.x), int(lo.y)
	wide, tall := int(hi.x) - x0 + 3, int(hi.y) - y0 + 1
	if len(cover) < wide * tall do cover = make([]f32, wide * tall * 2)
	slice.fill(cover[:wide * tall], 0)
	for q, i in line {
		a, b := q - V2{f32(x0), f32(y0)}, line[(i + 1) % len(line)] - V2{f32(x0), f32(y0)}
		if a.y == b.y do continue
		way: f32 = 1
		if a.y > b.y { a, b = b, a; way = -1 }
		slope := (b.x - a.x) / (b.y - a.y)
		x := a.x
		for y in int(a.y) ..< min(tall, int(math.ceil(b.y))) {
			high := min(f32(y + 1), b.y) - max(f32(y), a.y)
			next := x + slope * high
			l, r := min(x, next), max(x, next)
			x = next
			c0, c1 := int(l), int(math.ceil(r))
			row := cover[y * wide:][:wide]
			if c1 <= c0 + 1 {
				m := (l + r) / 2 - f32(c0)
				row[c0] += way * high * (1 - m); row[c0 + 1] += way * high * m
				continue
			}
			for k in c0 ..< c1 {
				u, v := max(l, f32(k)), min(r, f32(k + 1))
				part := high * (v - u) / (r - l)
				m := (u + v) / 2 - f32(k)
				row[k] += way * part * (1 - m); row[k + 1] += way * part * m
			}
		}
	}
	for y in 0 ..< tall {
		sum: f32
		for &c in cover[y * wide:][:wide] { sum += c; c = min(abs(sum), 1) }
	}
	return {x0, y0, wide, tall}
}

paint :: proc(out: []V3, d: []Dot, color: V3) {
	b := cover_of(d)
	for y in 0 ..< min(b.tall, H - b.y) do for x in 0 ..< min(b.wide, W - b.x) {
		t := cover[y * b.wide + x]
		if t > 0.002 { q := &out[(b.y + y) * W + b.x + x]; q^ += (color - q^) * t }
	}
}

plain: []f32

Patch :: struct { label: i32, dots: []Dot }
patches: [dynamic]Patch

fill_gaps :: proc() {
	bare := make([]f32, W * H)
	slice.fill(bare, 1)
	for l in order do for loop in best[l] {
		b := cover_of(dots_of(loop, i32(l), rank))
		for y in 0 ..< min(b.tall, H - b.y) do for x in 0 ..< min(b.wide, W - b.x) do bare[(b.y + y) * W + b.x + x] *= 1 - cover[y * b.wide + x]
		free_all(context.temp_allocator)
	}
	open :: proc(bare: []f32, x, y: int) -> bool {
		if bare[y * W + x] < GAP || lab(mean[label[y * W + x]]).x < 20 do return false
		for v in -3 ..= 3 do for u in -3 ..= 3 do if l := at(x + u, y + v); l < 0 || l == backdrop do return false
		return true
	}
	todo := make([dynamic][2]int)
	for y in 0 ..< H do for x in 0 ..< W {
		if !open(bare, x, y) || bare[y * W + x] * linalg.length(lab(mean[label[y * W + x]]) - lab(V3{10, 10, 12})) < SHOWS do continue
		own := label[y * W + x]
		clear(&todo)
		append(&todo, [2]int{x, y})
		bare[y * W + x] = 0
		reach: [8]f32
		slice.fill(reach[:], -1e9)
		for k := 0; k < len(todo); k += 1 {
			c := todo[k]
			for &r, i in reach { a := f32(i) * math.TAU / 8; r = max(r, linalg.dot(V2{f32(c.x), f32(c.y)} + 0.5, V2{math.cos(a), math.sin(a)}) + GROW) }
			for v in -1 ..= 1 do for u in -1 ..= 1 {
				q := c + {u, v}
				if abs(q.x - x) > 12 || abs(q.y - y) > 12 || at(q.x, q.y) != own || !open(bare, q.x, q.y) do continue
				bare[q.y * W + q.x] = 0
				append(&todo, q)
			}
		}
		d := make([]Dot, 8)
		for i in 0 ..< 8 {
			a, b := f32(i) * math.TAU / 8, f32(i + 1) * math.TAU / 8
			n, m := V2{math.cos(a), math.sin(a)}, V2{math.cos(b), math.sin(b)}
			r, t := reach[i], reach[(i + 1) % 8]
			d[i] = {V2{r * m.y - t * n.y, t * n.x - r * m.x} / linalg.cross(n, m), true}
		}
		append(&patches, Patch{own, d})
	}
}

off_line :: proc(z, a, b: V2) -> f32 {
	d := b - a
	return linalg.length(z - a - d * clamp(linalg.dot(z - a, d) / max(linalg.dot(d, d), 1e-6), 0, 1))
}

mend :: proc() {
	if plain == nil do plain = make([]f32, W * H)
	bad := make([dynamic]V2)
	for l in order do for loop in best[l] do for _ in 0 ..< 5 {
		clear(&bad)
		b := cover_of(dots_of(loop, -1, rank))
		for y in 0 ..< min(b.tall, H - b.y) do for x in 0 ..< min(b.wide, W - b.x) do plain[(b.y + y) * W + b.x + x] = cover[y * b.wide + x]
		c := cover_of(dots_of(loop, i32(l), rank))
		for y in 0 ..< min(c.tall, H - c.y) do for x in 0 ..< min(c.wide, W - c.x) {
			i := (c.y + y) * W + c.x + x
			d := cover[y * c.wide + x] - plain[i]
			plain[i] = 0
			if d < -0.2 || (d > 0.4 && (label[i] == backdrop || rank[label[i]] < rank[l])) do append(&bad, V2{f32(c.x + x) + 0.5, f32(c.y + y) + 0.5})
		}
		for y in 0 ..< min(b.tall, H - b.y) do for x in 0 ..< min(b.wide, W - b.x) {
			i := (b.y + y) * W + b.x + x
			if plain[i] > 0.2 do append(&bad, V2{f32(b.x + x) + 0.5, f32(b.y + y) + 0.5})
			plain[i] = 0
		}
		free_all(context.temp_allocator)
		if len(bad) == 0 do break
		for u in loop {
			ch := &chains[u.chain]
			n := len(ch.dots)
			for &k, i in ch.reach {
				if k == 0 do continue
				p, q, o := ch.dots[i].p, ch.dots[(i + 1) % n].p, ch.dots[(i + n - 1) % n].p
				for z in bad do if off_line(z, p, q) < NEAR_BAD || off_line(z, p, o) < NEAR_BAD { k = k > 0.4 ? k / 2 : 0; break }
			}
		}
	}
}

settle :: proc() {
	Pull :: struct { xx, xy, yy: f32, r: V2 }
	give :: proc(q: ^Pull, n: V2, off, w: f32) { q.xx += w * n.x * n.x; q.xy += w * n.x * n.y; q.yy += w * n.y * n.y; q.r += n * off * w }
	move :: proc(q: Pull) -> V2 {
		tr := q.xx + q.yy
		if tr < 0.05 do return {}
		k := tr * 0.04 + 0.05
		xx, yy := q.xx + k, q.yy + k
		det := xx * yy - q.xy * q.xy
		d := V2{yy * q.r.x - q.xy * q.r.y, xx * q.r.y - q.xy * q.r.x} / det
		l := linalg.length(d)
		return l > 0.6 ? d * (0.6 / l) : d
	}
	drawn := make([]V3, W * H)
	kept := make([][]Dot, len(chains))
	for ch, i in chains { kept[i] = make([]Dot, len(ch.dots)); copy(kept[i], ch.dots) }
	least: f32 = 1e30
	for turn in 0 ..= SETTLE {
		mend()
		slice.fill(drawn, mean[backdrop])
		for l in order do for loop in best[l] { paint(drawn, dots_of(loop, i32(l), rank), mean[l]); free_all(context.temp_allocator) }
		for st in strokes do paint(drawn, stroke_ring(st), st.color)
		wrong: f32
		for c, i in img do wrong += min(linalg.length(c - drawn[i]), 60)
		if wrong < least { least = wrong; for ch, i in chains do copy(kept[i], ch.dots) }
		if turn == SETTLE do break
		nodes := make(map[int]Pull)
		for &ch in chains {
			if ch.left < 0 || ch.right < 0 do continue
			n := len(ch.dots)
			closed := ch.a == ch.b && linalg.length(ch.pts[0] - ch.pts[len(ch.pts) - 1]) < 1e-4
			pulls := make([]Pull, n)
			ca, cb := mean[ch.left], mean[ch.right]
			for i in 0 ..< (closed ? n : n - 1) {
				g :: proc(d: []Dot, i: int, closed: bool) -> Dot { return d[closed ? (i + len(d)) % len(d) : clamp(i, 0, len(d) - 1)] }
				a, b := g(ch.dots, i, closed), g(ch.dots, i + 1, closed)
				ta, tb := hermite(g(ch.dots, i - 1, closed), a, b, g(ch.dots, i + 2, closed))
				steps := clamp(int(linalg.length(b.p - a.p) / 1.2), 2, 40)
				for j in 0 ..< steps {
					t := (f32(j) + 0.5) / f32(steps); t2, t3 := t * t, t * t * t
					p := a.p * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b.p * (3 * t2 - 2 * t3) + tb * (t3 - t2)
					v := linalg.normalize0(a.p * (6 * t2 - 6 * t) + ta * (3 * t2 - 4 * t + 1) + b.p * (6 * t - 6 * t2) + tb * (3 * t2 - 2 * t))
					out := V2{-v.y, v.x}
					bias: [2]V3
					for side in 0 ..< 2 {
						q := p + out * (side == 0 ? -1.5 : 1.5)
						l := at(int(q.x), int(q.y))
						if l != (side == 0 ? ch.left : ch.right) do continue
						c := img[ref[int(q.y) * W + int(q.x)]] - mean[l]
						if linalg.length(c) < 30 do bias[side] = c
					}
					d := (ca + bias[0]) - (cb + bias[1])
					dd := linalg.dot(d, d)
					if dd < 60 do continue
					off: f32
					for side in 0 ..< 2 do for k in 0 ..< 5 {
						q := p + out * ((f32(k) + 0.5) * 0.5 * (side == 0 ? -1 : 1))
						l := at(int(q.x), int(q.y))
						if l != ch.left && l != ch.right do break
						u := q - 0.5
						x, y := clamp(int(u.x), 0, W - 2), clamp(int(u.y), 0, H - 2)
						f := V2{u.x - f32(x), u.y - f32(y)}
						z := y * W + x
						r := (img[z] - drawn[z]) * (1 - f.x) * (1 - f.y) + (img[z + 1] - drawn[z + 1]) * f.x * (1 - f.y) + (img[z + W] - drawn[z + W]) * (1 - f.x) * f.y + (img[z + W + 1] - drawn[z + W + 1]) * f.x * f.y
						off += linalg.dot(r - bias[side], d) / dd * 0.5
					}
					w := dd / (dd + 400)
					h := 3 * t2 - 2 * t3
					off = clamp(off, -1.5, 1.5)
					give(&pulls[i], out, off, w * (1 - h)); give(&pulls[(i + 1) % n], out, off, w * h)
				}
			}
			if !closed do for e in 0 ..< 2 {
				key, k := e == 0 ? ch.a : ch.b, e == 0 ? 0 : n - 1
				q, o := nodes[key], pulls[k]
				nodes[key] = {q.xx + o.xx, q.xy + o.xy, q.yy + o.yy, q.r + o.r}
			}
			was := make([]V2, n)
			for d, i in ch.dots do was[i] = d.p
			for &d, i in ch.dots do if closed || (i > 0 && i < n - 1) {
				m := move(pulls[i])
				room := 0.3 * min(linalg.length(was[(i + 1) % n] - d.p), linalg.length(was[(i + n - 1) % n] - d.p))
				d.p += m * min(1, room / max(linalg.length(m), 1e-6))
			}
		}
		for &ch in chains {
			if ch.left < 0 || ch.right < 0 || (ch.a == ch.b && linalg.length(ch.pts[0] - ch.pts[len(ch.pts) - 1]) < 1e-4) do continue
			for e in 0 ..< 2 {
				key := e == 0 ? ch.a : ch.b
				x, y := key % (W + 1), key / (W + 1)
				if x == 0 || y == 0 || x == W || y == H do continue
				d := &ch.dots[e == 0 ? 0 : len(ch.dots) - 1]
				way := d.p + move(nodes[key]) - node_pos[key]
				d.p = node_pos[key] + way * min(1, ROAM / max(linalg.length(way), 1e-6))
			}
		}
	}
	for &ch, i in chains do copy(ch.dots, kept[i])
	mend()
}

/** How much of a shape stands inside another. */
share_inside :: proc(d, head: []Dot) -> f32 {
	n := 0
	for q in d {
		odd := false
		for a, i in head {
			b := head[(i + 1) % len(head)]
			if (a.p.y > q.p.y) != (b.p.y > q.p.y) && q.p.x < a.p.x + (q.p.y - a.p.y) / (b.p.y - a.p.y) * (b.p.x - a.p.x) do odd = !odd
		}
		if odd do n += 1
	}
	return f32(n) / f32(max(1, len(d)))
}

uncross :: proc(d: []Dot) -> []Dot {
	out := make([dynamic]Dot)
	append(&out, ..d)
	STEPS :: 8
	again: for len(out) > 6 {
		n := len(out)
		line := make([]V2, n * STEPS, context.temp_allocator)
		for i in 0 ..< n {
			a, b := out[i], out[(i + 1) % n]
			ta, tb := hermite(out[(i + n - 1) % n], a, b, out[(i + 2) % n])
			for j in 0 ..< STEPS {
				t := f32(j) / STEPS; t2, t3 := t * t, t * t * t
				line[i * STEPS + j] = a.p * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b.p * (3 * t2 - 2 * t3) + tb * (t3 - t2)
			}
		}
		m := len(line)
		for i in 0 ..< m do for j in i + 2 ..< m {
			if i == 0 && j == m - 1 do continue
			a, b, c, e := line[i], line[i + 1], line[j], line[(j + 1) % m]
			if linalg.cross(b - a, c - a) * linalg.cross(b - a, e - a) >= 0 || linalg.cross(e - c, a - c) * linalg.cross(e - c, b - c) >= 0 do continue
			u, v := i / STEPS, j / STEPS
			if v - u <= n / 2 {
				if u == v { ordered_remove(&out, v); continue again }
				for _ in u + 1 ..= v do ordered_remove(&out, u + 1)
			} else {
				resize(&out, v + 1)
				for _ in 0 ..= u do ordered_remove(&out, 0)
			}
			continue again
		}
		break
	}
	return out[:]
}

/** The least a loose piece measures, of the largest one, to count as part of the object like it: the dot of a question mark. */
PIECE :: 0.04

write :: proc(name, picture, out_path, svg_path: string) -> (shapes, dots: int) {
	head: []Dot
	most: f32
	rims := loops_of(rim[:])
	for loop in rims { d := dots_of(loop, -1, rank); a := area_of(d); if abs(a) > abs(most) { most = a; head = d } }
	head = uncross(head)
	lo, hi := V2(1e9), V2(-1e9)
	for loop in rims {
		d := dots_of(loop, -1, rank)
		if area_of(d) / most < PIECE do continue
		for q in d { lo = linalg.min(lo, q.p); hi = linalg.max(hi, q.p) }
	}
	mid := (lo + hi) / 2
	half := max(hi.x - lo.x, hi.y - lo.y) / 2

	tx, sv := strings.builder_make(), strings.builder_make()
	fmt.sbprintf(&tx, "# Measured by unpaint from %s\nview front\nround .4\n", picture)
	seen := make(map[string]bool)
	for q in inks do if q.share > 0 && !seen[q.word] { seen[q.word] = true; fmt.sbprintf(&tx, "colour %s %.3f %.3f %.3f\n", q.word, q.color.x / 255, q.color.y / 255, q.color.z / 255) }
	hex :: proc(c: V3) -> string { return fmt.tprintf("#%02x%02x%02x", min(int(c.x + 0.5), 255), min(int(c.y + 0.5), 255), min(int(c.z + 0.5), 255)) }
	fmt.sbprintf(&sv, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d"><rect width="100%%" height="100%%" fill="%s"/>`, W, H, hex(mean[backdrop]))
	line :: proc(tx, sv: ^strings.Builder, said: string, fill: string, d: []Dot, mid: V2, half: f32) {
		fmt.sbprintf(tx, "one %s flat :", said)
		n := len(d)
		for q in d do fmt.sbprintf(tx, " %.4f,%.4f%s", (q.p.x - mid.x) / half, (mid.y - q.p.y) / half, q.sharp ? "!" : "")
		fmt.sbprint(tx, "\n")
		if fill == "" do return
		fmt.sbprintf(sv, "\n<path fill=\"%s\" d=\"M%.2f %.2f", fill, d[0].p.x, d[0].p.y)
		for i in 0 ..< n {
			a, b := d[i], d[(i + 1) % n]
			ta, tb := hermite(d[(i + n - 1) % n], a, b, d[(i + 2) % n])
			c0, c1 := a.p + ta / 3, b.p - tb / 3
			fmt.sbprintf(sv, "C%.2f %.2f %.2f %.2f %.2f %.2f", c0.x, c0.y, c1.x, c1.y, b.p.x, b.p.y)
		}
		fmt.sbprint(sv, "Z\"/>")
	}
	said :: proc(name: string, word: string, rest: string) -> string {
		role, _, tone := strings.partition(word, ".")
		return fmt.tprintf("%s %s %s%s%s", name, role, tone, tone == "" ? "" : " ", rest)
	}
	line(&tx, &sv, "head ink line 2", "#0a0a0c", head, mid, half)
	shapes += 1; dots += len(head)
	place :: proc(d, head: []Dot) -> string { return share_inside(d, head) < 0.5 ? "bare line 0" : "in head line 0" }
	crumb := 0
	for loop in rims {
		d := dots_of(loop, -1, rank)
		if len(d) < 3 || area_of(d) * most <= 0 || share_inside(d, head) > 0 do continue
		line(&tx, &sv, fmt.tprintf("crumb%d ink %s", crumb, area_of(d) / most < PIECE ? "bare line 0" : "line 2"), "#0a0a0c", d, mid, half)
		crumb += 1; shapes += 1; dots += len(d)
	}
	for p, k in patches {
		q := inks[ink_of[p.label]]
		line(&tx, &sv, said(fmt.tprintf("g%d", k), q.word, place(p.dots, head)), hex(q.color), p.dots, mid, half)
		shapes += 1; dots += len(p.dots)
	}
	for l, k in order do for loop, part in best[l] {
		d := dots_of(loop, i32(l), rank)
		if len(d) < 3 || is_hole(l) do continue
		q := inks[ink_of[l]]
		line(&tx, &sv, said(part == 0 ? fmt.tprintf("s%d", k) : fmt.tprintf("s%d-%d", k, part), q.word, place(d, head)), hex(q.color), d, mid, half)
		shapes += 1; dots += len(d)
	}
	for s, k in strokes {
		d := stroke_ring(s)
		c := s.ellipse ? s.c : s.pts[len(s.pts) / 2]
		out := at(int(c.x), int(c.y)) == backdrop
		if !out && share_inside(d, head) < 0.05 do continue
		line(&tx, &sv, said(fmt.tprintf("m%d", k), inks[s.ink].word, out ? "bare line 0" : "in head line 0"), hex(inks[s.ink].color), d, mid, half)
		shapes += 1; dots += len(d)
	}
	holes := 0
	for l in order do if is_hole(l) do for loop in best[l] {
		d := dots_of(loop, i32(l), rank)
		if len(d) < 3 do continue
		holes += 1
		line(&tx, &sv, fmt.tprintf("gap%d ink in head through line 0", holes), hex(mean[backdrop]), d, mid, half)
		shapes += 1; dots += len(d)
	}
	for e, k in eyes do if e.hull != nil {
		d := make([]Dot, len(e.hull))
		for p, i in e.hull do d[i] = {p, false}
		line(&tx, &sv, fmt.tprintf("lid%d ink lid line 0", k + 1), "", d, mid, half)
	}
	fmt.sbprint(&sv, "\n</svg>\n")
	if os.write_entire_file(out_path, tx.buf[:]) != nil { fmt.eprintln("cannot write", out_path); os.exit(1) }
	if svg_path != "" do _ = os.write_entire_file(svg_path, sv.buf[:])
	return
}

main :: proc() {
	if len(os.args) < 3 { fmt.eprintln("unpaint PICTURE.png OUT.txt [OUT.svg]"); os.exit(1) }
	began := time.tick_now()
	pic, err := png.load_from_file(os.args[1], {.alpha_drop_if_present})
	if err != nil { fmt.eprintln("cannot read the picture:", err); os.exit(1) }
	W, H = pic.width, pic.height
	n := W * H
	img = make([]V3, n); label = make([]i32, n); ref = make([]i32, n)
	for i in 0 ..< n do for k in 0 ..< 3 do img[i][k] = f32(pic.pixels[i * pic.channels + min(k, pic.channels - 1)])
	name := filepath.stem(os.args[1])
	read_eyes(strings.concatenate({strings.trim_suffix(os.args[1], ".png"), ".txt"}))
	find_cores()
	split_shading()
	find_lines()
	flood()
	find_bands()
	find_marks()
	measure_regions()
	merge_regions(ALIKE, SPECK)
	split_fades()
	file_teeth()
	find_backdrop()
	drop_halo()
	choose_colours()
	find_eyes()
	name_colours()
	for turn in 0 ..< 4 {
		outline_all()
		settle()
		if turn == 3 || !blend_slivers(ENGINE_SLIM, turn < 2 ? 0 : 3) do break
		measure_regions()
	}
	half := half_wide()
	for l in order do #reverse for loop, k in best[l] do if slim(dots_of(loop, i32(l), rank), inks[ink_of[l]].word, half, ENGINE_SLIM) do ordered_remove(&best[l], k)
	fill_gaps()
	shapes, dots := write(name, os.args[1], os.args[2], len(os.args) > 3 ? os.args[3] : "")
	fmt.printf("%s %d shapes, %d of them marks, %d dots, %d colours, %d eyes, %.0f ms\n", name, shapes, len(strokes), dots, len(inks), len(eyes), time.duration_milliseconds(time.tick_since(began)))
}
