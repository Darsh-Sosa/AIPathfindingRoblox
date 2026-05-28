-- Connected Discord-GitHub
-- Discord Username: devlapar.
-- Roblox Username: Devlapar

local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")
local Workspace = game:GetService("Workspace")

-- RemoteEvent used for multiplayer communication.
-- This can later be connected to UI or sound effects.
local alertEvent = ReplicatedStorage:WaitForChild("GuardAlert")

-- Main configuration table storing
-- editable AI behavior values.
local CONFIG = {
	DetectionRange = 60,
	AttackRange = 20,
	PatrolWait = 0.02,
	WalkSpeed = 10,
	ChaseSpeed = 13,
	Damage = 15,
	RepathRate = 1,
	VisionAngle = 45,
	MaxHealth = 100
}

-- Finite state machine states.
-- Used to organize AI behavior cleanly.
local STATES = {
	Idle = "Idle",
	Patrol = "Patrol",
	Chase = "Chase",
	Attack = "Attack",
	Search = "Search"
}

-- Utility table stores reusable helper functions.
-- This improves code organization and avoids repeated logic.
local Utility = {}

-- Calculates distance between two Vector3 positions.
-- Used for target detection and attack checks.
function Utility.GetDistance(a,b)
	return (a - b).Magnitude
end

-- Uses dot product math to determine whether
-- a target is inside the guard's vision cone.
-- Demonstrates understanding of CFrame math.
function Utility.IsInView(originCF,targetPosition,angle)
	local direction = (targetPosition - originCF.Position).Unit
	local dot = originCF.LookVector:Dot(direction)
	local threshold = math.cos(math.rad(angle))

	return dot >= threshold
end

-- Creates tweens for smooth visual transitions.
-- TweenService is used for visual effects.
function Utility.Tween(instance,properties,duration)
	local tween = TweenService:Create(
		instance,
		TweenInfo.new(duration,Enum.EasingStyle.Sine),
		properties
	)

	tween:Play()

	return tween
end

-- Guard class using metatables for OOP structure.
-- Every NPC receives its own AI object.
local Guard = {}
Guard.__index = Guard

-- Constructor function initializing
-- every AI guard NPC.
function Guard.new(model)
	local self = setmetatable({},Guard)

	self.Model = model
	self.Humanoid = model:WaitForChild("Humanoid")
	self.Root = model:WaitForChild("HumanoidRootPart")

	self.CurrentState = STATES.Idle
	self.Target = nil
	self.LastKnownPosition = nil
	self.Path = nil
	self.Waypoints = {}
	self.NextWaypointIndex = 1
	self.LastPathTime = 0
	self.CurrentPatrolIndex = 1
	self.Alive = true

	-- Gets all patrol points tagged
	-- with CollectionService.
	self.PatrolPoints = CollectionService:GetTagged("PatrolPoint")

	-- Patrol points are sorted numerically
	-- so guards move correctly in order.
	table.sort(self.PatrolPoints,function(a,b)
		local numA = tonumber(a.Name:match("%d+")) or 0
		local numB = tonumber(b.Name:match("%d+")) or 0

		return numA < numB
	end)

	self.Humanoid.WalkSpeed = CONFIG.WalkSpeed
	self.Humanoid.MaxHealth = CONFIG.MaxHealth
	self.Humanoid.Health = CONFIG.MaxHealth

	self:Initialize()

	return self
end

-- Initializes humanoid events and starts
-- the main AI loop.
function Guard:Initialize()
	self.Humanoid.Died:Connect(function()
		self.Alive = false
		self:OnDeath()
	end)

	task.spawn(function()
		self:RunAI()
	end)
end

-- Creates visual effects and cleanup
-- when the NPC dies.
function Guard:OnDeath()
	local explosion = Instance.new("Explosion")

	explosion.Position = self.Root.Position
	explosion.BlastRadius = 0
	explosion.Parent = Workspace

	for _,part in ipairs(self.Model:GetDescendants()) do
		if part:IsA("BasePart") then
			Utility.Tween(part,{Transparency = 1},1)
		end
	end

	Debris:AddItem(self.Model,2)
end

-- Searches for the closest visible player.
-- Raycasting prevents wall vision.
function Guard:GetClosestTarget()
	local closestPlayer = nil
	local shortestDistance = CONFIG.DetectionRange

	for _,player in ipairs(Players:GetPlayers()) do
		local character = player.Character

		if character and character:FindFirstChild("HumanoidRootPart") then
			local humanoid = character:FindFirstChild("Humanoid")

			if humanoid and humanoid.Health > 0 then
				local targetRoot = character.HumanoidRootPart

				local distance = Utility.GetDistance(
					self.Root.Position,
					targetRoot.Position
				)

				if distance < shortestDistance then
					local inView = Utility.IsInView(
						self.Root.CFrame,
						targetRoot.Position,
						CONFIG.VisionAngle
					)

					if inView then
						local params = RaycastParams.new()

						params.FilterType = Enum.RaycastFilterType.Exclude
						params.FilterDescendantsInstances = {
							self.Model
						}

						local result = Workspace:Raycast(
							self.Root.Position,
							(targetRoot.Position - self.Root.Position),
							params
						)

						if result then
							if result.Instance:IsDescendantOf(character) then
								closestPlayer = player
								shortestDistance = distance
							end
						end
					end
				end
			end
		end
	end

	return closestPlayer
end

-- PathfindingService computes paths
-- around obstacles toward destinations.
function Guard:ComputePath(destination)
	local path = PathfindingService:CreatePath({
		AgentRadius = 2,
		AgentHeight = 5,
		AgentCanJump = true,
		AgentJumpHeight = 8,
		AgentMaxSlope = 45
	})

	local success,errorMessage = pcall(function()
		path:ComputeAsync(self.Root.Position,destination)
	end)

	if success and path.Status == Enum.PathStatus.Success then
		self.Path = path
		self.Waypoints = path:GetWaypoints()
		self.NextWaypointIndex = 1
	else
		warn("Path failed:",errorMessage)
	end
end

-- Follows generated path waypoints.
-- Handles jumping automatically.
function Guard:FollowPath()
	if not self.Path then
		return
	end

	local waypoint = self.Waypoints[self.NextWaypointIndex]

	if waypoint then
		if waypoint.Action == Enum.PathWaypointAction.Jump then
			self.Humanoid.Jump = true
		end

		self.Humanoid:MoveTo(waypoint.Position)

		self.Humanoid.MoveToFinished:Wait(0.1)

		self.NextWaypointIndex += 1
	end
end

-- Smoothly rotates the NPC toward targets.
-- Uses CFrame interpolation.
function Guard:FaceTarget(position)
	local direction = (position - self.Root.Position).Unit

	local lookCF = CFrame.lookAt(
		self.Root.Position,
		self.Root.Position + direction
	)

	self.Root.CFrame = self.Root.CFrame:Lerp(lookCF,0.15)
end

-- Creates a visual pulse effect
-- whenever the guard attacks.
function Guard:CreateAlertEffect()
	local pulse = Instance.new("Part")

	pulse.Shape = Enum.PartType.Ball
	pulse.Anchored = true
	pulse.CanCollide = false
	pulse.Material = Enum.Material.ForceField
	pulse.Color = Color3.fromRGB(255,0,0)
	pulse.Size = Vector3.new(1,1,1)
	pulse.CFrame = self.Root.CFrame
	pulse.Parent = Workspace

	Utility.Tween(pulse,{
		Size = Vector3.new(15,15,15),
		Transparency = 1
	},0.5)

	Debris:AddItem(pulse,1)
end

-- Patrol behavior moves guards
-- between tagged patrol points.
function Guard:Patrol()
	if #self.PatrolPoints == 0 then
		return
	end

	local point = self.PatrolPoints[self.CurrentPatrolIndex]

	self:ComputePath(point.Position)

	while self.NextWaypointIndex <= #self.Waypoints do
		if self.CurrentState ~= STATES.Patrol then
			break
		end

		self:FollowPath()

		task.wait()
	end

	self.CurrentPatrolIndex += 1

	if self.CurrentPatrolIndex > #self.PatrolPoints then
		self.CurrentPatrolIndex = 1
	end

	task.wait(CONFIG.PatrolWait)
end

-- Chase state constantly updates
-- paths toward the detected player.
function Guard:Chase()
	if not self.Target then
		return
	end

	local character = self.Target.Character

	if not character or not character:FindFirstChild("HumanoidRootPart") then
		self.Target = nil
		self.CurrentState = STATES.Search

		return
	end

	local targetRoot = character.HumanoidRootPart

	self.LastKnownPosition = targetRoot.Position

	self.Humanoid.WalkSpeed = CONFIG.ChaseSpeed

	self:FaceTarget(targetRoot.Position)

	if tick() - self.LastPathTime > CONFIG.RepathRate then
		self.LastPathTime = tick()

		self:ComputePath(targetRoot.Position)
	end

	self:FollowPath()

	local distance = Utility.GetDistance(
		self.Root.Position,
		targetRoot.Position
	)

	if distance <= CONFIG.AttackRange then
		self.CurrentState = STATES.Attack
	end
end

-- Attack state damages nearby players
-- and creates multiplayer effects.
function Guard:Attack()
	if not self.Target then
		self.CurrentState = STATES.Search

		return
	end

	local character = self.Target.Character

	if not character then
		self.CurrentState = STATES.Search

		return
	end

	local humanoid = character:FindFirstChild("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")

	if humanoid and root then
		self:FaceTarget(root.Position)

		local distance = Utility.GetDistance(
			self.Root.Position,
			root.Position
		)

		if distance <= CONFIG.AttackRange then
			self.Humanoid.Jump = true

			humanoid:TakeDamage(CONFIG.Damage)

			alertEvent:FireAllClients({
				Guard = self.Model.Name,
				Target = self.Target.Name,
				Damage = CONFIG.Damage
			})

			self:CreateAlertEffect()

			task.wait(1)
		else
			self.CurrentState = STATES.Chase
		end
	else
		self.CurrentState = STATES.Search
	end
end

-- Search state moves toward the player's
-- last known position after losing sight.
function Guard:Search()
	if self.LastKnownPosition then
		self:ComputePath(self.LastKnownPosition)

		while self.NextWaypointIndex <= #self.Waypoints do
			if self.CurrentState ~= STATES.Search then
				break
			end

			self:FollowPath()

			task.wait()
		end
	end

	self.Target = nil
	self.Humanoid.WalkSpeed = CONFIG.WalkSpeed
	self.CurrentState = STATES.Patrol
end

-- Main AI loop controlling all states.
-- Acts as the guard's decision system.
function Guard:RunAI()
	while self.Alive do
		local nearestTarget = self:GetClosestTarget()

		if nearestTarget then
			self.Target = nearestTarget

			if self.CurrentState ~= STATES.Attack then
				self.CurrentState = STATES.Chase
			end
		elseif self.CurrentState == STATES.Chase then
			self.CurrentState = STATES.Search
		elseif self.CurrentState == STATES.Idle then
			self.CurrentState = STATES.Patrol
		end

		if self.CurrentState == STATES.Patrol then
			self:Patrol()

		elseif self.CurrentState == STATES.Chase then
			self:Chase()

		elseif self.CurrentState == STATES.Attack then
			self:Attack()

		elseif self.CurrentState == STATES.Search then
			self:Search()
		end

		RunService.Heartbeat:Wait()
	end
end

-- Initializes every guard model
-- inside the workspace automatically.
local function InitializeGuards()
	for _,model in ipairs(Workspace:GetDescendants()) do
		if model:IsA("Model") and model.Name == "Guard" then
			if model:FindFirstChild("Humanoid")
				and model:FindFirstChild("HumanoidRootPart") then

				Guard.new(model)
			end
		end
	end
end

-- Detects newly inserted guards dynamically.
Workspace.DescendantAdded:Connect(function(descendant)
	if descendant:IsA("Model") and descendant.Name == "Guard" then
		task.wait(1)

		if descendant:FindFirstChild("Humanoid")
			and descendant:FindFirstChild("HumanoidRootPart") then

			Guard.new(descendant)
		end
	end
end)

InitializeGuards()
