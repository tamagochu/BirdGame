-- BirdMath: small math helpers with no game state.

local function clamp01(x)
	return math.clamp(x, 0, 1)
end

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function smoothstep(a, b, x)
	local t = clamp01((x - a) / (b - a))
	return t * t * (3 - 2 * t)
end

-- Frame-rate independent smoothing: the fraction of the remaining gap to close this frame
local function damp(response, dt)
	return 1 - math.exp(-response * dt)
end

local function horizontal(v)
	return Vector3.new(v.X, 0, v.Z)
end

-- Signed angle between two horizontal unit vectors; positive = b is to the left of a.
local function signedYawAngle(a, b)
	return math.atan2(a.Z * b.X - a.X * b.Z, a:Dot(b))
end

local function elevation(v)
	return math.asin(math.clamp(v.Y, -1, 1))
end

return {
	clamp01 = clamp01,
	lerp = lerp,
	smoothstep = smoothstep,
	damp = damp,
	horizontal = horizontal,
	signedYawAngle = signedYawAngle,
	elevation = elevation,
}