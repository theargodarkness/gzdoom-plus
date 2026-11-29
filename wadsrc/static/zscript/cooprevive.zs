// gzdoom-plus: co-op revive --------------------------------------------------
//
// A player who dies in co-op stays down where they fell. A team mate revives
// them by standing next to them and holding Use for a moment. The revived
// player gets up on the spot with part of their health and everything they
// were carrying.
//
// So that nobody is stuck, a downed player may still respawn at the start
// of the level the old way:
//   - after coop_revive_respawntime seconds (-1: never), or
//   - at once when nobody is left standing.
//
// PlayerPawn.DeathThink asks CanRespawn before it lets a player respawn.
// All settings are CVARs, defined in g_cvars.cpp.
//
//----------------------------------------------------------------------------

class CoopReviveHandler : EventHandler
{
	int DownTic[MAXPLAYERS];	// tic of death + 1, 0 = not down
	int Progress[MAXPLAYERS];	// tics of reviving done so far
	int Reviver[MAXPLAYERS];	// who is reviving this player, + 1. 0 = nobody

	clearscope static bool Enabled()
	{
		return coop_revive && multiplayer && !deathmatch;
	}

	clearscope static CoopReviveHandler Get()
	{
		return CoopReviveHandler(EventHandler.Find("CoopReviveHandler"));
	}

	clearscope static bool IsDown(int pnum)
	{
		return playeringame[pnum] && players[pnum].playerstate == PST_DEAD && players[pnum].mo != null;
	}

	clearscope static bool IsUp(int pnum)
	{
		return playeringame[pnum] && players[pnum].playerstate == PST_LIVE && players[pnum].mo != null && players[pnum].health > 0;
	}

	clearscope static bool AnyoneUp()
	{
		for (int i = 0; i < MAXPLAYERS; i++)
		{
			if (IsUp(i)) return true;
		}
		return false;
	}

	// Seconds until this downed player may respawn the old way.
	// 0 = now, -1 = not at all while somebody can still revive them.
	clearscope int RespawnWait(int pnum) const
	{
		if (!Enabled() || !AnyoneUp() || DownTic[pnum] == 0) return 0;
		if (coop_revive_respawntime < 0) return -1;
		int left = coop_revive_respawntime * GameTicRate - (level.maptime - (DownTic[pnum] - 1));
		return left <= 0 ? 0 : (left + GameTicRate - 1) / GameTicRate;
	}

	// Asked by PlayerPawn.DeathThink.
	clearscope static bool CanRespawn(PlayerInfo player)
	{
		if (!Enabled() || player.mo == null) return true;
		let h = Get();
		return h == null || h.RespawnWait(player.mo.PlayerNumber()) == 0;
	}

	clearscope static bool InReach(Actor helper, Actor body)
	{
		return helper.Distance2D(body) <= coop_revive_range && abs(helper.pos.Z - body.pos.Z) <= 64;
	}

	//------------------------------------------------------------------------

	override void PlayerDied(PlayerEvent e)
	{
		int pnum = e.PlayerNumber;
		if (pnum < 0 || pnum >= MAXPLAYERS) return;
		DownTic[pnum] = level.maptime + 1;
		Progress[pnum] = 0;
		Reviver[pnum] = 0;
	}

	// This covers both a revive and a respawn.
	override void PlayerRespawned(PlayerEvent e)
	{
		int pnum = e.PlayerNumber;
		if (pnum < 0 || pnum >= MAXPLAYERS) return;
		DownTic[pnum] = 0;
		Progress[pnum] = 0;
		Reviver[pnum] = 0;
	}

	private void Revive(int pnum, int helper)
	{
		let player = players[pnum];
		Progress[pnum] = 0;
		Reviver[pnum] = 0;

		if (!player.Resurrect())
		{
			// There is not enough left of them to get up. Let them respawn.
			DownTic[pnum] = 0;
			player.cls = null;
			player.playerstate = PST_REBORN;
			return;
		}
		DownTic[pnum] = 0;

		int health = max(1, player.mo.GetMaxHealth(true) * clamp(coop_revive_health, 1, 100) / 100);
		player.health = player.mo.health = health;
		player.mo.A_StartSound("misc/p_pkup", CHAN_AUTO);

		Console.Printf(StringTable.Localize("$COOPREVIVE_REVIVED"), players[helper].GetUserName(), player.GetUserName());
		let points = CoopPointsHandler(EventHandler.Find("CoopPointsHandler"));
		if (points != null) points.AwardBonus(helper, coop_points_revive, StringTable.Localize("$COOPREVIVE_POINTS"));
	}

	override void WorldTick()
	{
		if (!Enabled()) return;

		int needed = max(1, int(coop_revive_time * GameTicRate));
		for (int d = 0; d < MAXPLAYERS; d++)
		{
			if (!IsDown(d))
			{
				Progress[d] = 0;
				Reviver[d] = 0;
				continue;
			}
			if (DownTic[d] == 0) DownTic[d] = level.maptime + 1;	// died before this was switched on

			// The nearest team mate who is holding Use next to the body.
			let body = players[d].mo;
			int helper = -1;
			double best = 1e9;
			for (int a = 0; a < MAXPLAYERS; a++)
			{
				if (a == d || !IsUp(a) || !(players[a].cmd.buttons & BT_USE)) continue;
				let mo = players[a].mo;
				if (!InReach(mo, body)) continue;
				double dist = mo.Distance2D(body);
				if (dist < best)
				{
					best = dist;
					helper = a;
				}
			}

			if (helper < 0)
			{
				// Letting go loses the progress quickly, but not at once.
				Reviver[d] = 0;
				Progress[d] = max(0, Progress[d] - 3);
				continue;
			}
			Reviver[d] = helper + 1;
			if (++Progress[d] >= needed) Revive(d, helper);
		}
	}

	//------------------------------------------------------------------------
	//
	// HUD
	//
	//------------------------------------------------------------------------

	private ui void DrawCentered(Font fnt, int color, double cx, double y, String text, double scale)
	{
		Screen.DrawText(fnt, color, cx - fnt.StringWidth(text) * scale / 2, y, text, DTA_ScaleX, scale, DTA_ScaleY, scale);
	}

	private ui void DrawBar(double cx, double y, double scale, double frac)
	{
		int w = int(90 * scale);
		int h = max(2, int(4 * scale));
		int x = int(cx - w / 2);
		Screen.Dim("000000", 0.6, x - 1, int(y) - 1, w + 2, h + 2);
		Screen.Dim("40E060", 1., x, int(y), int(w * clamp(frac, 0., 1.)), h);
	}

	override void RenderOverlay(RenderEvent e)
	{
		if (gamestate != GS_LEVEL || !Enabled() || automapactive) return;
		int me = consoleplayer;
		if (me < 0 || me >= MAXPLAYERS || !playeringame[me]) return;

		Font fnt = smallfont;
		double scale = max(1., Screen.GetHeight() / 400.);
		double line = (fnt.GetHeight() + 2) * scale;
		double cx = Screen.GetWidth() / 2.;
		double needed = max(1., coop_revive_time * GameTicRate);

		if (IsDown(me))
		{
			double y = Screen.GetHeight() * 0.62;
			DrawCentered(fnt, Font.CR_RED, cx, y, StringTable.Localize("$COOPREVIVE_DOWN"), scale * 1.3);
			y += line * 1.5;
			if (Reviver[me] > 0)
			{
				DrawCentered(fnt, Font.CR_GREEN, cx, y, String.Format(StringTable.Localize("$COOPREVIVE_BEINGREVIVED"), players[Reviver[me] - 1].GetUserName()), scale);
				y += line;
				DrawBar(cx, y, scale, Progress[me] / needed);
			}
			else
			{
				int wait = RespawnWait(me);
				if (wait == 0) DrawCentered(fnt, Font.CR_WHITE, cx, y, StringTable.Localize("$COOPREVIVE_RESPAWNNOW"), scale);
				else if (wait > 0) DrawCentered(fnt, Font.CR_WHITE, cx, y, String.Format(StringTable.Localize("$COOPREVIVE_RESPAWNIN"), wait), scale);
				else DrawCentered(fnt, Font.CR_WHITE, cx, y, StringTable.Localize("$COOPREVIVE_WAIT"), scale);
			}
			return;
		}

		if (!IsUp(me)) return;
		let mymo = players[me].mo;
		int nearest = -1;
		double nearestdist = 1e9;

		for (int d = 0; d < MAXPLAYERS; d++)
		{
			if (d == me || !IsDown(d)) continue;
			let body = players[d].mo;
			double dist = mymo.Distance2D(body);

			// A marker over the body, wherever it is.
			bool ok;
			double sx, sy;
			[ok, sx, sy] = Screen.WorldToHud(body.pos + (0, 0, 40));
			if (ok)
			{
				sx = clamp(sx, 20 * scale, Screen.GetWidth() - 20 * scale);
				sy = clamp(sy, 20 * scale, Screen.GetHeight() - 30 * scale);
				double ms = scale * 0.9;
				int sq = int(6 * ms);
				Screen.Dim("000000", 0.7, int(sx) - sq - 1, int(sy) - sq - 1, sq * 2 + 2, sq * 2 + 2);
				Screen.Dim(players[d].GetDisplayColor(), 1., int(sx) - sq, int(sy) - sq, sq * 2, sq * 2);
				// A white cross on it.
				int t = max(1, sq / 3);
				Screen.Dim("FFFFFF", 1., int(sx) - t, int(sy) - sq + t, t * 2, (sq - t) * 2);
				Screen.Dim("FFFFFF", 1., int(sx) - sq + t, int(sy) - t, (sq - t) * 2, t * 2);
				String label = String.Format("%s  %d m", players[d].GetUserName(12), int(dist / 32));
				DrawCentered(fnt, Font.CR_WHITE, sx, sy + sq + 2 * ms, label, ms * 0.8);
			}

			if (InReach(mymo, body) && dist < nearestdist)
			{
				nearest = d;
				nearestdist = dist;
			}
		}

		if (nearest >= 0)
		{
			double y = Screen.GetHeight() * 0.62;
			DrawCentered(fnt, Font.CR_GREEN, cx, y, String.Format(StringTable.Localize("$COOPREVIVE_PROMPT"), players[nearest].GetUserName()), scale);
			if (Reviver[nearest] == me + 1)
			{
				DrawBar(cx, y + line, scale, Progress[nearest] / needed);
			}
		}
	}
}
