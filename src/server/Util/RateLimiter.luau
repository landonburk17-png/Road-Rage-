--[[
	RateLimiter: token bucket for RemoteEvents. Never trust client spam.

	local honkLimit = RateLimiter.new(4, 1) -- 4 calls per second, short bursts allowed
	if not honkLimit:allow(player) then return end

	Keys are held weakly, so Player keys clean themselves up after the player leaves.
]]

local RateLimiter = {}
RateLimiter.__index = RateLimiter

-- Calls refused by every limiter together, for the playtest monitor (PlaytestService): a jump means
-- a client spamming a remote, by bug or on purpose.
RateLimiter.rejected = 0

function RateLimiter.new(maxCalls: number, perSeconds: number)
	return setmetatable({
		capacity = maxCalls,
		refillPerSecond = maxCalls / perSeconds,
		buckets = setmetatable({}, { __mode = "k" }),
	}, RateLimiter)
end

function RateLimiter:allow(key: any): boolean
	local now = os.clock()
	local bucket = self.buckets[key]
	if not bucket then
		bucket = { tokens = self.capacity, last = now }
		self.buckets[key] = bucket
	end
	bucket.tokens = math.min(self.capacity, bucket.tokens + (now - bucket.last) * self.refillPerSecond)
	bucket.last = now
	if bucket.tokens >= 1 then
		bucket.tokens -= 1
		return true
	end
	RateLimiter.rejected += 1
	return false
end

return RateLimiter
