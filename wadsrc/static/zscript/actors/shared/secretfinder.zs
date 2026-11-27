// gzdoom-plus: Secret Finder ------------------------------------------------
//
// A tool that helps the player track down undiscovered secrets.
//
//   Passive detector: while the tool is carried, a hot/cold meter and a beep
//                     tell the player how close the nearest undiscovered
//                     secret is, without saying where it is.
//                     This part is purely local presentation (ui scope).
//
//   Pulse:            'netevent secretfinder_pulse' marks the nearest
//                     undiscovered secret on the automap and shows a HUD
//                     arrow pointing at it for a while.
//
// A "secret" is anything that counts towards the level's secret total:
//   - sectors that still carry the secret flag
//   - SecretTrigger things that have not been activated
//   - actors flagged COUNTSECRET that have not been picked up / killed
//
// Related CVARs (defined in g_cvars.cpp):
//   sv_secretfinder, secretfinder_detector, secretfinder_beep,
//   secretfinder_volume, secretfinder_range
//
//----------------------------------------------------------------------------

class SecretFinderMarker : MapMarker
{
	Sector TrackedSector;
	Actor TrackedActor;
	bool TracksActor;

	override void Tick ()
	{
		// The marker has nothing to animate. It only waits for its secret to be found.
		bool pending = TracksActor ? SecretFinder.IsActorPending(TrackedActor)
			: (TrackedSector != null && TrackedSector.isSecret());
		if (!pending) Destroy();
	}
}

class SecretFinder : Inventory
{
	const PULSE_COOLDOWN = 35 * 3;		// tics between two pulses
	const PULSE_DURATION = 35 * 30;		// how long the HUD arrow stays up
	const UNITS_PER_METER = 32.;

	Sector PulseSector;
	Actor PulseActor;
	bool PulseIsActor;
	bool PulseValid;
	Vector2 PulsePos;
	int PulseExpire;
	int NextPulse;

	Default
	{
		Inventory.MaxAmount 1;
		Inventory.Icon "AMRKA0";
		Tag "$TAG_SECRETFINDER";
		+INVENTORY.UNDROPPABLE
		+INVENTORY.UNTOSSABLE
		+INVENTORY.UNCLEARABLE
	}

	//------------------------------------------------------------------------
	//
	// Shared helpers. These only read map state, so both the playsim and the
	// HUD may call them.
	//
	//------------------------------------------------------------------------

	clearscope static bool IsActorPending (Actor a)
	{
		if (a == null) return false;
		if (a is "SecretTrigger") return true;	// these destroy themselves when triggered
		if (!a.bCountSecret) return false;
		let inv = Inventory(a);
		if (inv != null && inv.Owner != null) return false;
		if (a.bKilled || a.bCorpse) return false;
		return true;
	}

	clearscope static void GatherActors (out Array<Actor> list)
	{
		list.Clear();
		let it = ThinkerIterator.Create("Actor");
		Actor a;
		while ((a = Actor(it.Next())) != null)
		{
			if (IsActorPending(a)) list.Push(a);
		}
	}

	// Distance from a point to the outline of a sector.
	clearscope static double DistToSector (Sector sec, Vector2 p)
	{
		int n = sec.lines.Size();
		if (n == 0) return level.Vec2Diff(p, sec.centerspot).Length();

		double best = 1e30;
		for (int i = 0; i < n; i++)
		{
			Line l = sec.lines[i];
			Vector2 a = l.v1.p;
			Vector2 d = l.delta;
			double len2 = d dot d;
			double t = len2 > 0 ? clamp(((p - a) dot d) / len2, 0., 1.) : 0.;
			double dist = (a + d * t - p).Length();
			if (dist < best) best = dist;
		}
		return best;
	}

	// Finds the nearest undiscovered secret to a point.
	// Exactly one of the returned sector/actor is set when something was found.
	clearscope static bool, double, Sector, Actor FindNearest (Vector2 p, Array<Actor> actors)
	{
		double best = 1e30;
		Sector bestsec = null;
		Actor bestact = null;

		Sector here = level.PointInSector(p);
		int n = level.Sectors.Size();
		for (int i = 0; i < n; i++)
		{
			Sector sec = level.Sectors[i];
			if (!sec.isSecret()) continue;
			double dist = (sec == here) ? 0. : DistToSector(sec, p);
			if (dist < best)
			{
				best = dist;
				bestsec = sec;
			}
		}

		for (int i = 0; i < actors.Size(); i++)
		{
			Actor a = actors[i];
			if (!IsActorPending(a)) continue;
			double dist = level.Vec2Diff(p, a.pos.XY).Length();
			if (dist < best)
			{
				best = dist;
				bestsec = null;
				bestact = a;
			}
		}

		return (bestsec != null || bestact != null), best, bestsec, bestact;
	}

	// Is the last pulse still pointing at an undiscovered secret?
	clearscope bool PulseActive () const
	{
		if (!PulseValid || level.maptime >= PulseExpire) return false;
		if (PulseIsActor) return IsActorPending(PulseActor);
		return PulseSector != null && PulseSector.isSecret();
	}

	//------------------------------------------------------------------------
	//
	// Pulse
	//
	//------------------------------------------------------------------------

	void Pulse ()
	{
		if (Owner == null || Owner.health <= 0) return;
		if (level.maptime < NextPulse) return;
		NextPulse = level.maptime + PULSE_COOLDOWN;

		Array<Actor> actors;
		GatherActors(actors);

		bool found;
		double dist;
		Sector sec;
		Actor act;
		[found, dist, sec, act] = FindNearest(Owner.pos.XY, actors);

		if (!found)
		{
			PulseValid = false;
			Owner.A_StartSound("misc/secretfinder_fail", CHAN_AUTO, CHANF_UI | CHANF_LOCAL, 1., ATTN_NONE);
			Owner.A_Log(StringTable.Localize("$SECRETFINDER_NONELEFT"), true);
			return;
		}

		PulseValid = true;
		PulseIsActor = act != null;
		PulseActor = act;
		PulseSector = sec;
		PulsePos = act != null ? act.pos.XY : sec.centerspot;
		PulseExpire = level.maptime + PULSE_DURATION;

		// One automap marker per secret is enough, no matter how often it gets pulsed.
		bool marked = false;
		let it = ThinkerIterator.Create("SecretFinderMarker", STAT_MAPMARKER);
		SecretFinderMarker mk;
		while ((mk = SecretFinderMarker(it.Next())) != null)
		{
			if (mk.TracksActor ? (act != null && mk.TrackedActor == act) : (sec != null && mk.TrackedSector == sec))
			{
				marked = true;
				break;
			}
		}
		if (!marked)
		{
			double z = act != null ? act.pos.Z : sec.floorplane.ZatPoint(PulsePos);
			mk = SecretFinderMarker(Actor.Spawn("SecretFinderMarker", (PulsePos, z), NO_REPLACE));
			if (mk != null)
			{
				mk.TracksActor = act != null;
				mk.TrackedActor = act;
				mk.TrackedSector = sec;
			}
		}

		Owner.A_StartSound("misc/secretfinder_pulse", CHAN_AUTO, CHANF_UI | CHANF_LOCAL, 1., ATTN_NONE);
		Owner.A_Log(String.Format(StringTable.Localize("$SECRETFINDER_LOCATED"), int(dist / UNITS_PER_METER + 0.5)), true);
	}

	// Pulse data refers to the map it was made on.
	override void Travelled ()
	{
		Super.Travelled();
		PulseValid = false;
		PulseSector = null;
		PulseActor = null;
		PulseExpire = 0;
		NextPulse = 0;
	}
}

//----------------------------------------------------------------------------
//
// Hands out the tool, routes the pulse command and draws the HUD parts.
//
// Everything in ui scope here works for 'consoleplayer' only.
// (Split-screen will have to run this once per local viewport.)
//
//----------------------------------------------------------------------------

class SecretFinderHandler : EventHandler
{
	ui int LastMapTime;
	ui int NextBeep;
	ui int NextGather;
	ui bool DetFound;
	ui double DetDist;
	ui Array<Actor> ActorCache;

	private void GiveFinder (int pnum)
	{
		if (!sv_secretfinder) return;
		let mo = players[pnum].mo;
		if (mo != null && mo.FindInventory("SecretFinder") == null)
		{
			mo.GiveInventoryType("SecretFinder");
		}
	}

	override void PlayerEntered (PlayerEvent e) { GiveFinder(e.PlayerNumber); }
	override void PlayerSpawned (PlayerEvent e) { GiveFinder(e.PlayerNumber); }
	override void PlayerRespawned (PlayerEvent e) { GiveFinder(e.PlayerNumber); }

	override void NetworkProcess (ConsoleEvent e)
	{
		if (e.Name ~== "secretfinder_pulse" && e.Player >= 0 && playeringame[e.Player])
		{
			let mo = players[e.Player].mo;
			if (mo == null) return;
			let finder = SecretFinder(mo.FindInventory("SecretFinder"));
			if (finder != null) finder.Pulse();
		}
	}

	private ui SecretFinder LocalFinder ()
	{
		if (gamestate != GS_LEVEL) return null;
		let mo = players[consoleplayer].mo;
		if (mo == null || mo.health <= 0) return null;
		return SecretFinder(mo.FindInventory("SecretFinder"));
	}

	//------------------------------------------------------------------------
	//
	// Passive detector
	//
	//------------------------------------------------------------------------

	override void UiTick ()
	{
		let finder = LocalFinder();
		if (finder == null || !secretfinder_detector)
		{
			DetFound = false;
			return;
		}

		int t = level.maptime;
		if (t == LastMapTime) return;	// game is paused
		if (t < LastMapTime)
		{
			NextBeep = 0;
			NextGather = 0;
		}
		LastMapTime = t;

		// Walking all actors is the expensive part, so do that only once per second.
		if (t >= NextGather)
		{
			SecretFinder.GatherActors(ActorCache);
			NextGather = t + 35;
		}

		if ((t & 3) == 0 || !DetFound)
		{
			[DetFound, DetDist] = SecretFinder.FindNearest(finder.Owner.pos.XY, ActorCache);
		}

		double range = secretfinder_range;
		if (DetFound && DetDist <= range && secretfinder_beep && t >= NextBeep)
		{
			double closeness = 1. - DetDist / range;
			S_StartSound("misc/secretfinder_beep", CHAN_AUTO, CHANF_UI, secretfinder_volume, ATTN_NONE, 0.8 + 0.7 * closeness);
			NextBeep = t + int(5 + 40 * (1. - closeness));
		}
	}

	//------------------------------------------------------------------------
	//
	// HUD
	//
	//------------------------------------------------------------------------

	override void RenderOverlay (RenderEvent e)
	{
		let finder = LocalFinder();
		if (finder == null) return;

		int s = max(1, Screen.GetHeight() / 360);
		int cx = Screen.GetWidth() / 2;
		int y = 6 * s;
		Font fnt = smallfont;

		// Hot/cold meter
		double range = secretfinder_range;
		if (secretfinder_detector && DetFound && DetDist <= range)
		{
			double closeness = clamp(1. - DetDist / range, 0., 1.);
			String label = StringTable.Localize("$SECRETFINDER_METER");
			Screen.DrawText(fnt, Font.CR_GOLD, cx - fnt.StringWidth(label) * s / 2, y, label, DTA_ScaleX, s, DTA_ScaleY, s);
			y += (fnt.GetHeight() + 2) * s;

			int w = 80 * s;
			int h = 4 * s;
			Screen.Dim("000000", 0.6, cx - w / 2 - s, y - s, w + 2 * s, h + 2 * s);
			Color cold = "4080FF";
			Color hot = "FF3020";
			Color fill = Color(255,
				int(cold.r + (hot.r - cold.r) * closeness),
				int(cold.g + (hot.g - cold.g) * closeness),
				int(cold.b + (hot.b - cold.b) * closeness));
			Screen.Dim(fill, 1., cx - w / 2, y, max(s, int(w * closeness)), h);
			y += h + 5 * s;
		}

		// Pulse arrow
		if (finder.PulseActive())
		{
			Vector2 diff = level.Vec2Diff(e.ViewPos.XY, finder.PulsePos);
			double rel = atan2(diff.Y, diff.X) - e.ViewAngle;
			double r = 9. * s;
			Vector2 c = (cx, y + r);
			Color col = "FFD800";
			double thick = 1.5 * s;

			// Up on screen is straight ahead.
			Vector2 tip = c + (-sin(rel), -cos(rel)) * r;
			Vector2 left = c + (-sin(rel + 145), -cos(rel + 145)) * r;
			Vector2 right = c + (-sin(rel - 145), -cos(rel - 145)) * r;
			Vector2 notch = c - (-sin(rel), -cos(rel)) * (r * 0.3);
			Screen.DrawThickLine(tip.X, tip.Y, left.X, left.Y, thick, col);
			Screen.DrawThickLine(left.X, left.Y, notch.X, notch.Y, thick, col);
			Screen.DrawThickLine(notch.X, notch.Y, right.X, right.Y, thick, col);
			Screen.DrawThickLine(right.X, right.Y, tip.X, tip.Y, thick, col);

			String dist = String.Format(StringTable.Localize("$SECRETFINDER_DISTANCE"), int(diff.Length() / SecretFinder.UNITS_PER_METER + 0.5));
			Screen.DrawText(fnt, Font.CR_GOLD, cx - fnt.StringWidth(dist) * s / 2, y + 2 * r + 2 * s, dist, DTA_ScaleX, s, DTA_ScaleY, s);
		}
	}
}
