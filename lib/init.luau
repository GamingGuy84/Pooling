--!strict

--[[
	High-performance generic object pooling module for Roblox Instances.

	Features:
	- Generic Luau typing
	- Explicit self parameters (no colon syntax)
	- Dynamic expansion
	- Prewarming
	- Acquire / Release semantics
	- Bulk release
	- Destroy support
	- Optional reset callback
	- Defensive validation
	- Optimized for low allocation pressure

	Recommended usage:
		local bulletPool = ObjectPool.new(bulletTemplate, 100, 25)

		local bullet = ObjectPool.Acquire(bulletPool)
		bullet.Parent = workspace.Projectiles

		ObjectPool.Release(bulletPool, bullet)
]]

local ObjectPool = {}
ObjectPool.__index = ObjectPool

type InUseMap<T> = {[T]: boolean}
type OwnedMap<T> = {[T]: boolean}

export type Pool<T> = {
	Template: T,

	Available: {T},
	InUse: InUseMap<T>,
	Owned: OwnedMap<T>,

	ExpandSize: number,
	CreatedCount: number,

	Destroyed: boolean,

	Reset: ((instance: T) -> ())?,

	Acquire: (self: Pool<T>, parent: Instance?) -> T,
	Release: (self: Pool<T>, instance: T) -> (),
	ReleaseAll: (self: Pool<T>) -> (),
	Prewarm: (self: Pool<T>, amount: number) -> (),
	Expand: (self: Pool<T>, amount: number?) -> (),
	Destroy: (self: Pool<T>) -> (),
	GetAvailableCount: (self: Pool<T>) -> number,
	GetInUseCount: (self: Pool<T>) -> number,
}

local DEFAULT_EXPAND_SIZE = 16

--[[
	Internal utility used to reset common transient state.
]]
local function resetTransientState(instance: Instance)
	instance.Parent = nil

	if instance:IsA("BasePart") then
		instance.AssemblyLinearVelocity = Vector3.zero
		instance.AssemblyAngularVelocity = Vector3.zero
		instance.Anchored = false
	elseif instance:IsA("ParticleEmitter") then
		instance.Enabled = false
	elseif instance:IsA("Trail") then
		instance.Enabled = false
	elseif instance:IsA("Beam") then
		instance.Enabled = false
	elseif instance:IsA("Sound") then
		instance.Playing = false
		instance.TimePosition = 0
	end
end

--[[
	Creates a new object pool.

	@param template The template instance to clone.
	@param initialSize Initial pool size.
	@param expandSize Number of instances added during expansion.
	@param reset Optional reset callback.

	@return Pool<T>
]]
function ObjectPool.new<T>(
	template: T,
	initialSize: number?,
	expandSize: number?,
	reset: ((instance: T) -> ())?
): Pool<T>
	assert(typeof(template) == "Instance", "Template must be an Instance")

	local pool = setmetatable({
		Template = template,

		Available = table.create(initialSize or 0),
		InUse = {},
		Owned = {},

		ExpandSize = expandSize or DEFAULT_EXPAND_SIZE,
		CreatedCount = 0,

		Destroyed = false,

		Reset = reset,
	}, ObjectPool) :: any

	if (initialSize or 0) > 0 then
		ObjectPool.Prewarm(pool, initialSize :: number)
	end

	return pool
end

--[[
	Expands the pool by cloning additional instances.

	@param self Pool<T>
	@param amount Optional amount to expand by.
]]
function ObjectPool.Expand<T>(
	self: Pool<T>,
	amount: number?
)
	assert(not self.Destroyed, "Attempt to use destroyed pool")

	local expandAmount = amount or self.ExpandSize
	local available = self.Available
	local template = self.Template

	local startIndex = #available

	for i = 1, expandAmount do
		local instance = (template :: any):Clone() :: T

		resetTransientState(instance :: any)

		local insertIndex = startIndex + i

		available[insertIndex] = instance
		self.Owned[instance] = true
	end

	self.CreatedCount += expandAmount
end

--[[
	Prewarms the pool with additional instances.

	@param self Pool<T>
	@param amount Number of instances to allocate.
]]
function ObjectPool.Prewarm<T>(
	self: Pool<T>,
	amount: number
)
	assert(not self.Destroyed, "Attempt to use destroyed pool")
	assert(amount >= 0, "Prewarm amount must be non-negative")

	ObjectPool.Expand(self, amount)
end

--[[
	Acquires an instance from the pool.

	Automatically expands if no free instances exist.

	@param self Pool<T>
	@param parent Optional parent.

	@return T
]]
function ObjectPool.Acquire<T>(
	self: Pool<T>,
	parent: Instance?
): T
	assert(not self.Destroyed, "Attempt to use destroyed pool")

	local available = self.Available
	local availableCount = #available

	if availableCount == 0 then
		ObjectPool.Expand(self)
		availableCount = #available
	end

	local instance = available[availableCount]
	available[availableCount] = nil

	self.InUse[instance] = true

	if parent ~= nil then
		(instance :: any).Parent = parent
	end

	return instance
end

--[[
	Releases an instance back into the pool.

	@param self Pool<T>
	@param instance Instance to release.
]]
function ObjectPool.Release<T>(
	self: Pool<T>,
	instance: T
)
	assert(not self.Destroyed, "Attempt to use destroyed pool")

	if not self.Owned[instance] then
		error("Attempt to release foreign instance", 2)
	end

	if not self.InUse[instance] then
		error("Attempt to double release instance", 2)
	end

	self.InUse[instance] = nil

	resetTransientState(instance :: any)

	local reset = self.Reset
	if reset ~= nil then
		reset(instance)
	end

	local available = self.Available
	available[#available + 1] = instance
end

--[[
	Releases all active instances back into the pool.

	@param self Pool<T>
]]
function ObjectPool.ReleaseAll<T>(
	self: Pool<T>
)
	assert(not self.Destroyed, "Attempt to use destroyed pool")

	local available = self.Available
	local reset = self.Reset

	for instance in self.InUse do
		resetTransientState(instance :: any)

		if reset ~= nil then
			reset(instance)
		end

		available[#available + 1] = instance
	end

	table.clear(self.InUse)
end

--[[
	Destroys the pool and all managed instances.

	After destruction the pool becomes unusable.

	@param self Pool<T>
]]
function ObjectPool.Destroy<T>(
	self: Pool<T>
)
	if self.Destroyed then
		return
	end

	self.Destroyed = true

	for i = 1, #self.Available do
		local instance : any = self.Available[i]
		instance:Destroy()
		self.Available[i] = nil
	end

	for instance in self.InUse do
		(instance :: any):Destroy()
	end

	table.clear(self.InUse)
	table.clear(self.Owned)

	self.Template = nil :: any
	self.Reset = nil
	self.CreatedCount = 0
end

--[[
	Returns number of available instances.

	@param self Pool<T>

	@return number
]]
function ObjectPool.GetAvailableCount<T>(
	self: Pool<T>
): number
	return #self.Available
end

--[[
	Returns number of active in-use instances.

	@param self Pool<T>

	@return number
]]
function ObjectPool.GetInUseCount<T>(
	self: Pool<T>
): number
	local count = 0

	for _ in self.InUse do
		count += 1
	end

	return count
end

return ObjectPool