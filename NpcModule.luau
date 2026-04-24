--!strict


-- Script by kaktuvss
-- It's a Npc module that handles the movement and behavior of a Npc. Main idea is Npc chasing player
-- Logic of Npc: Patrol(random point) -> Chase(Player) -> Attack(Player) -> Search(Player) -> Retreat(point that far away from player)


local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local PathfindingService = game:GetService("PathfindingService")

local Utils = ReplicatedStorage:WaitForChild("Utils")
local Janitor = require(Utils:WaitForChild("Janitor")) -- Janitor is a module that help us to clean up easily memory (as connections and instances)
local StateMachine = require(Utils:WaitForChild("StateMachine")) -- StateMachine is a module that help us to manage the state of the Npc
local AnimationController = require(Utils:WaitForChild("AnimationController")) -- AnimationController is a module that help us to manage the animations of the Npc

local Floor = workspace:WaitForChild("Floor") -- Floor is a folder that contains all walkable parts for npc

local Npc = {}
Npc.__index = Npc -- Setting up metatable. It helps to manipulate object with class methods

-- export type helps to autocomplete names (like Part.Position) in scripts for easier reading, and can be accessed by other scripts

export type Config = { -- Config is a table that contains all the constant configuration
	DETECT_RANGE: number,
	DETECT_ANGLE_OF_VIEW: number,
	DETECT_ANGLE_OF_VIEW_IN_CHASE: number,
	DETECT_RAYCAST_AMOUNT: number,
	DETECT_RAYCAST_BETWEEN_DIFFERENCE: number,
	CHASE_DISTANCE_DIFFERENCE: number,
	WAYPOINT_REACH_DISTANCE: number,
	SEARCH_TIME: number,
	ATTACK_COOLDOWN: number,
	ATTACK_RANGE: number,
	ATTACK_FORCE: number,
	ATTACK_UPWARD_FORCE: number,
	WALK_WALK_SPEED: number,
	RUN_WALK_SPEED: number,
	ATTACK_DAMAGE: number,
	RETREAT_DISTANCE: number,
}
export type Detections = { -- Detections is a table that contains all the variables that can be changed 
	TargetPosition: Vector3,
	RetreatPosition: Vector3?,
	PatrolPosition: Vector3?,
	CurrentWaypoint: number,
	Waypoints: {PathWaypoint},
	MapPoints: {Vector3},
	Target: Model?,
}
export type DetectionParams = { -- DetectionParams handle the filter parameters for detections such a raycast
	TargetRayCastFilter: RaycastParams,
}
export type Debounces = { -- Debounces is a table that contains all the debounces (boolean values that preventing sript to spam an logic and reseting by time)
	_CanCalculatePath: boolean,
	_CanSearch: boolean,
	_CanAttack: boolean,
}

export type Npc = typeof( -- All values that handle this class
	setmetatable({} :: {
		Model: Model,
		Humanoid: Humanoid,
		HumanoidRootPart: BasePart,
		Path: Path,
		
		StateMachine: StateMachine.StateMachine,
		AnimationController: AnimationController.AnimationController,
		Janitor: Janitor.Janitor,
		
		Config: Config,
		Detections: Detections,
		DetectionParams: DetectionParams,
		Debounces: Debounces,
	}, Npc)
)

function Npc.new(model: Model, Animations: {[AnimationController.Animations]: string})
	local self = setmetatable({}, Npc) :: Npc
	
	self.Model = model
	self.Humanoid = model:WaitForChild("Humanoid") :: Humanoid
	self.HumanoidRootPart = model:WaitForChild("HumanoidRootPart") :: BasePart
	self.Path = PathfindingService:CreatePath({
		AgentRadius = self.HumanoidRootPart.Size.X,
		
		Costs = {
			Door = 1, -- This is a custom cost that makes npc go smoothly through the doors
			DoorFrame = math.huge,
		}
	})
	
	self.StateMachine = StateMachine.new("Patrol")
	self.Janitor = Janitor.new()
	self.AnimationController = AnimationController.new(Animations, model, self.StateMachine)
	
	self.Config = {
		DETECT_RANGE = 100,
		DETECT_ANGLE_OF_VIEW = 0,
		DETECT_ANGLE_OF_VIEW_IN_CHASE = -1,
		DETECT_RAYCAST_AMOUNT = 7, -- insert only odd numbers
		DETECT_RAYCAST_BETWEEN_DIFFERENCE = 1,
		CHASE_DISTANCE_DIFFERENCE = 6,
		WAYPOINT_REACH_DISTANCE = 1,
		SEARCH_TIME = 3.0,
		ATTACK_COOLDOWN = 2.5,
		ATTACK_RANGE = 10,
		ATTACK_FORCE = 120,
		ATTACK_UPWARD_FORCE = 20,
		WALK_WALK_SPEED = 6,
		RUN_WALK_SPEED = 12,
		ATTACK_DAMAGE = 40,
		RETREAT_DISTANCE = 100,
	} 
	self.Detections = {
		TargetPosition = Vector3.zero,
		RetreatPosition = nil,
		PatrolPosition = nil,
		CurrentWaypoint = 0,
		Waypoints = {},
		MapPoints = {},
		Target = nil,
	} 
	self.DetectionParams = {
		TargetRayCastFilter = RaycastParams.new(),
	}
	self.Debounces = {
		_CanCalculatePath = true,
		_CanSearch = true,
		_CanAttack = true,
	}  
	
	self:SetUp()
	
	return self
end	

function Npc.SetUp(self: Npc) -- setting up all needed values and functions for npc to work
	self.DetectionParams.TargetRayCastFilter.FilterType = Enum.RaycastFilterType.Exclude -- make raycast to hit all except npc parts
	self.DetectionParams.TargetRayCastFilter.FilterDescendantsInstances = {self.Model}

	for i,floor in pairs(Floor:GetChildren()) do -- setting points(Vector3) for patrol and retreat logic
		if not floor:IsA("BasePart") then 
			continue
		end

		local x,z = floor.Size.X, floor.Size.Z
		local offset = Vector3.zero
		if x >= z then
			offset = Vector3.new(x,0,0)
		else
			offset = Vector3.new(0,0,z)
		end

		for i = -1,1,1 do
			local position = floor.CFrame:PointToWorldSpace(offset / 3 * i) -- PointToWorldSpace helps to set center of the part as a start of x,y coordinates for easily manipulating with it's coordinats ignoring orientation
			table.insert(self.Detections.MapPoints, position)

		end
	end

	local Transitions : {[StateMachine.State] : {StateMachine.State}} = { -- setting transitions for state machine
		["Patrol"] = {"Chase"},
		["Chase"] = {"Attack", "Search"},
		["Attack"] = {"Search", "Chase"},
		["Search"] = {"Retreat", "Chase"},
		["Retreat"] = {"Patrol", "Chase"},
	}
	self.StateMachine.Transitions = Transitions

	local stateChanged = function(state) -- callback for state changes to change noc walk speed depending on state
		self:ChangeWalkSpeed()
	end

	self.StateMachine:StateChanged(stateChanged)

	self.Janitor:Add(self.StateMachine) -- adding janitor to clean up everything when need

	self.Janitor:Add(self.Model)

	self.Janitor:Add(RunService.Heartbeat:Connect(function() 
		self:Update()
	end))
end


function Npc.Update(self: Npc) -- function that is called every frame and fires state functions
	local state = self.StateMachine:GetCurrentState()

	if state == "Search" then
		self:Search()

	elseif state == "Patrol" then
		self:Patrol()

	elseif state == "Chase" then
		self:Chase()

	elseif state == "Retreat" then
		self:Retreat()

	elseif state == "Attack" then
		self:Attack()

	end

	local isOnLastWaypoint = #self.Detections.Waypoints ~= 0 and self:IsOnLastWaypoint() -- reseting patrol waypoints if npc is on last waypoint
	if state == "Patrol" and isOnLastWaypoint then 
		self.Detections.PatrolPosition = nil
	end

	self:WaypointUpdate() -- updating waypoints
end

function Npc.Patrol(self: Npc) -- geting random position to patrol and moving to it,start chasing target if detected
	if self:TryChase() then 
		return
	end

	if not self.Detections.PatrolPosition and self.Debounces._CanCalculatePath then -- calculating patrol position if it is not calculated
		local target = self:GetPatrolPosition()

		local path = self:CalculatePath(target)

		if path then
			self.Detections.PatrolPosition = target
		end
	end

	self:MoveToWaypoint()
end

function Npc.Chase(self: Npc) -- moving to target position and start searching if target is not detected
	if self:TryAttack() then -- attacking if target detected and stop chasing
		return
	end
	if self:isLoseTarget() then -- start searching if target is not detected
		return
	end

	self:TryRecalculateChasePath() -- recalculate path if target moved far enough or Npc is on last waypoint

	self:MoveToWaypoint()
end

function Npc.Attack(self: Npc) -- attacking and start chasing 
	if self.Debounces._CanAttack == false then
		return
	end

	self.Debounces._CanAttack = false

	task.delay(self.Config.ATTACK_COOLDOWN, function() -- after attack cooldown npc start chasing. task.delay allowing to fire an function after a specified delay
		self.Debounces._CanAttack = true

		self.Detections.CurrentWaypoint = #self.Detections.Waypoints -- reseting waypoints so npc could calculate path again
		self.StateMachine:ChangeState("Chase")
	end)

	self:DashToTarget() -- dashing to target due assembly linear velocity

	self:DamageTarget() -- dealing damage to target
end

function Npc.Search(self: Npc) -- idling for a while and start chasing if target is detected, otherwise start retreating
	if self:TryChase() then 
		return
	end

	if self.Debounces._CanSearch == false then
		return
	end
	self.Debounces._CanSearch = false

	task.delay(self.Config.SEARCH_TIME, function()
		if self.StateMachine:GetCurrentState() == "Search" then -- start retreating if npc is still in searching state
			self.Detections.RetreatPosition = nil
			self.StateMachine:ChangeState("Retreat")
		end

		self.Debounces._CanSearch = true
	end)
end

function Npc.Retreat(self: Npc) -- getting retreat point and start moving towards it, start chasing if target is detected during retreat or patrol if not
	if self:TryChase() then 
		return
	end

	if not self.Detections.RetreatPosition and self.Debounces._CanCalculatePath then -- calculating retreat position if it is not calculated. 
		local target = self:GetRetreatPosition()

		local path = self:CalculatePath(target)

		if path then
			self.Detections.RetreatPosition = target
		end
	end

	if self.Detections.RetreatPosition and #self.Detections.Waypoints > 0 and self:IsOnLastWaypoint() then -- start patroling if reached last waypoint
		self.Detections.PatrolPosition = nil
		self.StateMachine:ChangeState("Patrol")
		return
	end

	self:MoveToWaypoint()
end


function Npc.TryAttack(self: Npc): boolean -- attacking if target is detected and npc can attack
	if self:CanAttack() and self:DetectTarget() then 
		self.StateMachine:ChangeState("Attack")
		return true
	end

	return false
end

function Npc.TryChase(self: Npc): boolean -- start chasing if target is detected
	if self:DetectTarget() then 
		self.Detections.CurrentWaypoint = #self.Detections.Waypoints -- making npc think that it reached last waypoint to recalculate path
		self.StateMachine:ChangeState("Chase")
		return true
	end
	
	return false
end

function Npc.TryRecalculateChasePath(self: Npc): boolean -- calculating new path if npc is far from target or reached last waypoint and can see target
	local TargetPosition = self:GetTargetPositionOrMapPoint()
	local Distance = (self.Detections.TargetPosition - TargetPosition).Magnitude

	if self.Debounces._CanCalculatePath and (Distance > self.Config.CHASE_DISTANCE_DIFFERENCE or self:IsOnLastWaypoint()) and self:DetectTarget() then
		self.Detections.TargetPosition = TargetPosition

		self:CalculatePath(TargetPosition)
		return true
	end

	return false
end

function Npc.isLoseTarget(self: Npc): boolean -- checking if npc is a on last waypoint and can't see target and if target is not detected - start searching
	if self:IsOnLastWaypoint() and not self:DetectTarget() then
		self.StateMachine:ChangeState("Search")
		return true
	end

	return false
end

function Npc.DamageTarget(self: Npc) -- dealing damage to target
	if self.Detections.Target then 
		local targetHumanoid = self.Detections.Target:FindFirstChild("Humanoid") :: Humanoid

		if targetHumanoid then
			targetHumanoid:TakeDamage(self.Config.ATTACK_DAMAGE)

		end

	end
end

function Npc.DashToTarget(self: Npc) -- setting npc velocity to dash to target
	local TargetPosition = self:GetTargetPositionOrMapPoint()
	local HorizontalForce = (TargetPosition - self.HumanoidRootPart.Position).Unit * self.Config.ATTACK_FORCE -- getting target direction and multiply it by force
	local VerticalForce = Vector3.new(0, self.Config.ATTACK_UPWARD_FORCE, 0) -- jump force

	self.HumanoidRootPart.AssemblyLinearVelocity += HorizontalForce + VerticalForce  -- Applying force to player. Which is a rate of change center of mass of character in studs per second
end


function Npc.DetectTarget(self: Npc): boolean -- returns true if target is detected
	if not self:IsTarget() then -- checking if target is not nil
		return false
	end
	
	local TargetPosition = self:GetTargetPositionOrMapPoint()
	local TargetDistance = self:GetTargetDistance(TargetPosition)

	if not self:IsTargetInRange(TargetPosition, TargetDistance) then -- checking if target is in detect range
		return false
	end

	local TargetDirection = self:GetTargetDirection(TargetPosition)
	
	if not self:IsTargetInAngleOfSight(TargetPosition, TargetDirection) then -- checking if target is in angle of sight using vector dot product
		return false
	end
	
	if not self:IsTargetInLineOfSight(TargetPosition, TargetDistance, TargetDirection) then -- checking if target is in line of sight using raycasting
		return false
	end

	return true
end

function Npc.IsTarget(self: Npc): boolean -- checking if target is not nil
	if self.Detections.Target then
		return true
	end
		
	return false
end

function Npc.IsTargetInRange(self: Npc, TargetPosition: Vector3, Distance: number): boolean	-- checking if target is in detect range
	if Distance > self.Config.DETECT_RANGE then
		return false
	end
	
	return true
end

function Npc.IsTargetInAngleOfSight(self: Npc, TargetPosition: Vector3, Direction: Vector3): boolean -- checking if target is in angle of sight using vector dot product
	local LookVector = self.HumanoidRootPart.CFrame.LookVector -- getting npc look direction
	local Dot = LookVector:Dot(Direction) -- Dot product help to check how much 1 vector is looking toward 2 vector. When vectors are normolized - 1 means that vectors looking in same direction, 0 mena they perpendicular, and -1 means that they look in opposite direction 

	local AngleOfView = self.StateMachine:GetCurrentState() == "Chase" and self.Config.DETECT_ANGLE_OF_VIEW_IN_CHASE or self.Config.DETECT_ANGLE_OF_VIEW -- Getting angle of view based on current state

	if Dot < AngleOfView then -- Checking if target is in angle of sight and return false if it is not
		return false
	end
	
	return true
end

function Npc.IsTargetInLineOfSight(self: Npc, TargetPosition: Vector3, Distance: number, Direction: Vector3): boolean -- checking if there is no obstacle between npc and target using raycasting
	local Origin = self.HumanoidRootPart.Position -- Getting raycast origin
	local DistanceOffset = self.Config.DETECT_RANGE / Distance -- Offset helping to keep same distance between rays despite of distance 
	Direction = Direction * self.Config.DETECT_RANGE -- getting raycast destination

	local rayCount = (self.Config.DETECT_RAYCAST_AMOUNT - 1) / 2 -- Getting amount of rays for for cycle

	for i = -rayCount, rayCount do -- Creating multiple raycasts between npc and target to check if npc can see target. Multiply raycasts help to prevent situation where target position is blocked, but you can still see target part
		local RayOffset = Vector3.new(self.Config.DETECT_RAYCAST_BETWEEN_DIFFERENCE, 0, 0) * i * DistanceOffset -- adding offset 
		local RayCastResult = workspace:Raycast(Origin,  Direction + RayOffset, self.DetectionParams.TargetRayCastFilter) -- creating raycast

		if RayCastResult and RayCastResult.Instance.Parent == self.Detections.Target then -- Checking if raycast hit target and returning true if it is
			return true
		end
	end
	
	return false
end



function Npc.ChangeWalkSpeed(self: Npc) -- changing walk speed depending on state
	local state = self.StateMachine:GetCurrentState()

	if state == "Chase" then
		self.Humanoid.WalkSpeed = self.Config.RUN_WALK_SPEED

	else
		self.Humanoid.WalkSpeed = self.Config.WALK_WALK_SPEED

	end
end

function Npc.MoveToWaypoint(self: Npc) -- moving to waypoint if it is
	if #self.Detections.Waypoints == 0 or self:IsOnLastWaypoint() then -- checking if waypoints exist and if npc is on last waypoint and return if it is
		return
	end

	local CurrentWaypointPosition = self.Detections.Waypoints[self.Detections.CurrentWaypoint].Position -- Getting current waypoint position

	self.Humanoid:MoveTo(CurrentWaypointPosition) -- moving npc to waypoint position
end

function Npc.WaypointUpdate(self: Npc) -- updating waypoint if npc reached current waypoint based on distance
	if not (#self.Detections.Waypoints > 0 and not self:IsOnLastWaypoint()) then -- if not waypoints or npc is on last waypoint then return
		return
	end
	
	local CurrentWaypointPosition = self.Detections.Waypoints[self.Detections.CurrentWaypoint].Position
	local NpcPosition = Vector3.new(self.HumanoidRootPart.Position.X, 0, self.HumanoidRootPart.Position.Z) -- removing Y value to make it easier to compare positions
	CurrentWaypointPosition = Vector3.new(CurrentWaypointPosition.X, 0, CurrentWaypointPosition.Z) -- removing Y value to make it easier to compare positions

	local Distance = (CurrentWaypointPosition - NpcPosition).Magnitude

	if Distance <= self.Config.WAYPOINT_REACH_DISTANCE then -- if npc is close to current waypoint then updating current waypoint value
		self.Detections.CurrentWaypoint += 1

	end
end

function Npc.CalculatePath(self: Npc, targetPosition: Vector3): boolean -- calculates path to target position and returns if it was succesful
	if self.Debounces._CanCalculatePath == false then -- using debounces to prevent spamming path calculations 
		return false
	end
	self.Debounces._CanCalculatePath = false

	local succes, error = pcall(function() -- pcall helps to handle function errors. It has 2 values (succes and error), if succes is true then function works correctly, if it is false then function has error and error value will have information about error
		self.Path:ComputeAsync(self.HumanoidRootPart.Position, targetPosition) -- computing path to target position using pathfing service
	end)

	if succes and self.Path.Status == Enum.PathStatus.Success then -- checking if path was calculated correctly and if it is then setting waypoints and current waypoint value
		self.Detections.Waypoints = self.Path:GetWaypoints()
		self.Detections.CurrentWaypoint = 2 -- setting current waypoint to second waypoint because first waypoint is always the same as npc's position
		self.Debounces._CanCalculatePath = true
		return true

	else
		warn(error)
		self.Debounces._CanCalculatePath = true
		return false

	end
end


function Npc.IsOnLastWaypoint(self: Npc): boolean -- check if npc finished walking through waypoints
	return self.Detections.CurrentWaypoint >= #self.Detections.Waypoints
end

function Npc.CanAttack(self: Npc): boolean	-- checks all requirements to attack and returns if npc can attack
	if not self:IsTarget() then -- checking if target exists
		return false
	end
	
	local TargetPosition = self:GetTargetPositionOrMapPoint()
	local Distance = (self.HumanoidRootPart.Position - TargetPosition).Magnitude
	
	return self.Debounces._CanAttack and Distance <= self.Config.ATTACK_RANGE -- checking if npc is close enough to attack and cooldown is over
end

function Npc.GetRetreatPosition(self: Npc): Vector3 -- returns position to retreat to depending on distance from target
	local Points: {[number] : {Position : Vector3, Distance : number}} = {} -- setting table to sort points by distance from target

	local targetPosition = self:GetTargetPositionOrMapPoint()

	for _, point in pairs(self.Detections.MapPoints) do -- adding points to table
		local pointdata = {
			Position = point,
			Distance = (targetPosition - point).Magnitude
		}
		table.insert(Points, pointdata)
	end
	table.sort(Points, function(a: {Position : Vector3, Distance : number}, b) -- sorting points by distance
		return a.Distance < b.Distance
	end)

	for i, point in pairs(Points) do -- looping through sorted points
		if point.Distance > self.Config.RETREAT_DISTANCE then -- returning first point that is more than retreat distance 
			return point.Position
			
		end
		
	end
	
	return Points[#Points].Position -- if there is no point that is more than retreat distance, return furthest point
end

function Npc.GetPatrolPosition(self: Npc): Vector3 -- returns random point to patrol
	return self.Detections.MapPoints[math.random(1, #self.Detections.MapPoints)]
end

function Npc.GetTargetPositionOrMapPoint(self: Npc): Vector3 -- returns target position or randmom point if target doesnt exist
	if self.Detections.Target then
		return self.Detections.Target:GetPivot().Position
	else
		return self.Detections.MapPoints[math.random(1, #self.Detections.MapPoints)]
	end
end

function Npc.GetTargetDirection(self: Npc, TargetPosition: Vector3): Vector3
	return (TargetPosition - self.HumanoidRootPart.Position).Unit -- Normalizing vector to get direction. Normalized vector is a vector that has a length from (-1 to 1 in float) and still points in the same direction.
end

function Npc.GetTargetDistance(self: Npc, TargetPosition: Vector3): number
	return (TargetPosition - self.HumanoidRootPart.Position).Magnitude -- Magnitude is a length of a vector
end

return Npc


