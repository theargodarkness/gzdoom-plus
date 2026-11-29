// gzdoom-plus: co-op points and hit feedback --------------------------------
//
// Co-op points: a friendly competition inside co-op. Kills earn points that
// depend on what was killed and how. Points are counted per level.
//
//   base points   the monster's starting health times coop_points_basescale,
//                 more for bosses
//   bonuses       long shot, point blank, melee, exploding barrel, overkill;
//                 each a percentage of the base points
//   multi kill    a fixed bonus for kills in quick succession
//   combo         every kill within a few seconds of the last one raises a
//                 multiplier for the whole kill
//   assists       for players who hurt the monster but did not kill it
//   dying         costs a percentage of the player's points
//
// Hit feedback (works in single player too): a marker at the crosshair, a
// sound, and damage numbers that float up from the monster.
//
// All settings are CVARs, defined in g_cvars.cpp.
//
//----------------------------------------------------------------------------

// What the players have done to one monster so far.
class CoopPointsDamage play
{
	Actor victim;
	int dmg[MAXPLAYERS];
	int lastPlayer;		// who damaged it last, -1 if that was not a player
	int lastTic;
}

class CoopPointsPopup play
{
	int player;
	int points;
	String text;
	int tic;
}

class CoopDamageNumber play
{
	int player;
	Actor victim;
	Vector3 pos;
	int damage;
	int tic;
	bool kill;
}

class CoopPointsHandler : EventHandler
{
	const POPUP_TICS = 35 * 3;
	const MAX_POPUPS = 4;
	const NUMBER_MERGE_TICS = 8;
	const NUMBER_MAX_TICS = 35 * 3;

	int Score[MAXPLAYERS];
	int Kills[MAXPLAYERS];
	int Assists[MAXPLAYERS];
	int Deaths[MAXPLAYERS];
	int ComboCount[MAXPLAYERS];
	int ComboExpire[MAXPLAYERS];
	int BestCombo[MAXPLAYERS];
	int MultiCount[MAXPLAYERS];
	int MultiExpire[MAXPLAYERS];
	int BestMulti[MAXPLAYERS];
	int LongestShot[MAXPLAYERS];	// in map units

	// These hold the tic + 1, so that 0 means 'never'.
	int LastHitTic[MAXPLAYERS];
	int LastKillTic[MAXPLAYERS];
	int LastHitSound[MAXPLAYERS];

	Array<CoopPointsDamage> Damage;
	Array<CoopPointsPopup> Popups;
	Array<CoopDamageNumber> Numbers;

	clearscope static bool Active()
	{
		return coop_points && multiplayer && !deathmatch;
	}

	//------------------------------------------------------------------------
	//
	// Bookkeeping
	//
	//------------------------------------------------------------------------

	private int FindDamage(Actor victim)
	{
		for (int i = 0; i < Damage.Size(); i++)
		{
			if (Damage[i].victim == victim) return i;
		}
		return -1;
	}

	private void AddPopup(int pnum, int points, String text)
	{
		let p = new("CoopPointsPopup");
		p.player = pnum;
		p.points = points;
		p.text = text;
		p.tic = level.maptime;
		Popups.Push(p);
	}

	private void AddNumber(int pnum, Actor victim, int damage, bool kill)
	{
		int tic = level.maptime;
		for (int i = Numbers.Size() - 1; i >= 0; i--)
		{
			let n = Numbers[i];
			if (n.player == pnum && n.victim == victim && tic - n.tic <= NUMBER_MERGE_TICS)
			{
				// A shotgun blast or a burst of bullets reads better as one number.
				n.damage += damage;
				n.kill |= kill;
				return;
			}
		}
		let n = new("CoopDamageNumber");
		n.player = pnum;
		n.victim = victim;
		n.pos = victim.pos + (0, 0, victim.height * 0.8);
		n.damage = damage;
		n.tic = tic;
		n.kill = kill;
		Numbers.Push(n);
	}

	// For other systems that want to hand out points (reviving, for one).
	void AwardBonus(int pnum, int points, String text)
	{
		if (!Active() || points == 0 || pnum < 0 || pnum >= MAXPLAYERS) return;
		Score[pnum] += points;
		AddPopup(pnum, points, text);
	}

	override void WorldTick()
	{
		// Clear out what nobody is looking at any more.
		int tic = level.maptime;
		if ((tic & 15) != 0) return;

		for (int i = Popups.Size() - 1; i >= 0; i--)
		{
			if (tic - Popups[i].tic > POPUP_TICS) Popups.Delete(i);
		}
		for (int i = Numbers.Size() - 1; i >= 0; i--)
		{
			if (tic - Numbers[i].tic > NUMBER_MAX_TICS) Numbers.Delete(i);
		}
		for (int i = Damage.Size() - 1; i >= 0; i--)
		{
			if (Damage[i].victim == null) Damage.Delete(i);
		}
	}

	//------------------------------------------------------------------------
	//
	// Damage: hit feedback, and who gets credit later
	//
	//------------------------------------------------------------------------

	override void WorldThingDamaged(WorldEvent e)
	{
		let victim = e.Thing;
		if (victim == null || e.Damage <= 0) return;
		if (!victim.bIsMonster || victim.bFriendly || victim.player != null) return;

		let src = e.DamageSource;
		int tic = level.maptime;
		int idx = FindDamage(victim);

		if (src == null || src.player == null || src.player.mo != src)
		{
			// Something else got in between.
			if (idx >= 0) Damage[idx].lastPlayer = -1;
			return;
		}

		int pnum = src.PlayerNumber();
		bool killed = victim.health <= 0;

		LastHitTic[pnum] = tic + 1;
		if (killed) LastKillTic[pnum] = tic + 1;
		if (hitmarker_sound && (killed || LastHitSound[pnum] != tic + 1))
		{
			LastHitSound[pnum] = tic + 1;
			src.A_StartSound(killed ? "misc/hitmarker_kill" : "misc/hitmarker_hit", CHAN_AUTO, CHANF_UI | CHANF_LOCAL, hitmarker_volume, ATTN_NONE);
		}
		AddNumber(pnum, victim, e.Damage, killed);

		if (!Active()) return;

		CoopPointsDamage rec;
		if (idx >= 0)
		{
			rec = Damage[idx];
		}
		else
		{
			rec = new("CoopPointsDamage");
			rec.victim = victim;
			Damage.Push(rec);
		}
		rec.dmg[pnum] += e.Damage;
		rec.lastPlayer = pnum;
		rec.lastTic = tic;
	}

	//------------------------------------------------------------------------
	//
	// Kills
	//
	//------------------------------------------------------------------------

	private int BasePoints(Actor victim)
	{
		double pts = victim.GetSpawnHealth() * coop_points_basescale;
		if (victim.bBoss) pts *= coop_points_bossmult;
		// Round to tens, which reads better.
		return max(10, int(pts / 10. + 0.5) * 10);
	}

	private void AwardKill(int pnum, Actor killer, Actor victim, Actor inflictor, int base)
	{
		int tic = level.maptime;
		int bonus = 0;	// percent of the base points
		String tags = "";

		int dist = int(killer.Distance3D(victim));
		if (dist > LongestShot[pnum]) LongestShot[pnum] = dist;

		bool melee = victim.DamageTypeReceived == 'Melee';
		if (melee && coop_points_melee_bonus > 0)
		{
			bonus += coop_points_melee_bonus;
			tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_MELEE"));
		}
		else if (inflictor != null && inflictor is "ExplosiveBarrel" && coop_points_barrel_bonus > 0)
		{
			bonus += coop_points_barrel_bonus;
			tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_BARREL"));
		}
		else if (dist >= coop_points_longshot_dist && coop_points_longshot_bonus > 0)
		{
			bonus += coop_points_longshot_bonus;
			tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_LONGSHOT"));
		}
		else if (dist <= coop_points_pointblank_dist && coop_points_pointblank_bonus > 0)
		{
			bonus += coop_points_pointblank_bonus;
			tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_POINTBLANK"));
		}
		if (victim.health < victim.GetGibHealth() && coop_points_overkill_bonus > 0)
		{
			bonus += coop_points_overkill_bonus;
			tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_OVERKILL"));
		}

		// Kills in quick succession.
		int flat = 0;
		if (MultiExpire[pnum] != 0 && tic <= MultiExpire[pnum]) MultiCount[pnum]++;
		else MultiCount[pnum] = 1;
		MultiExpire[pnum] = tic + int(coop_points_multikill_time * GameTicRate);
		if (MultiCount[pnum] > BestMulti[pnum]) BestMulti[pnum] = MultiCount[pnum];
		if (MultiCount[pnum] > 1 && coop_points_multikill_bonus > 0)
		{
			flat = coop_points_multikill_bonus * min(MultiCount[pnum] - 1, 9);
			if (MultiCount[pnum] == 2) tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_DOUBLE"));
			else if (MultiCount[pnum] == 3) tags.AppendFormat("%s, ", StringTable.Localize("$COOPPTS_TRIPLE"));
			else tags.AppendFormat("%s x%d, ", StringTable.Localize("$COOPPTS_MULTI"), MultiCount[pnum]);
		}

		// The combo chain.
		if (ComboExpire[pnum] != 0 && tic <= ComboExpire[pnum]) ComboCount[pnum]++;
		else ComboCount[pnum] = 1;
		ComboExpire[pnum] = tic + int(coop_points_combo_time * GameTicRate);
		if (ComboCount[pnum] > BestCombo[pnum]) BestCombo[pnum] = ComboCount[pnum];
		double mult = ComboMultiplier(pnum);

		int points = int((base * (100 + bonus) / 100. + flat) * mult + 0.5);
		Score[pnum] += points;
		Kills[pnum]++;

		if (mult > 1.001) tags.AppendFormat("x%.1f, ", mult);
		if (tags.Length() >= 2) tags.Truncate(tags.Length() - 2);
		AddPopup(pnum, points, tags);
	}

	clearscope double ComboMultiplier(int pnum) const
	{
		if (ComboCount[pnum] <= 1 || level.maptime > ComboExpire[pnum]) return 1.;
		return min(max(1., coop_points_combo_max), 1. + (ComboCount[pnum] - 1) * coop_points_combo_step);
	}

	override void WorldThingDied(WorldEvent e)
	{
		let victim = e.Thing;
		if (victim == null || victim.player != null || !victim.bIsMonster || victim.bFriendly) return;

		int idx = FindDamage(victim);
		if (idx < 0) return;
		let rec = Damage[idx];
		Damage.Delete(idx);
		if (!Active()) return;

		// The killing blow was reported as damage just before this.
		int kp = (rec.lastTic == level.maptime) ? rec.lastPlayer : -1;
		int base = BasePoints(victim);
		if (kp >= 0 && playeringame[kp] && players[kp].mo != null)
		{
			AwardKill(kp, players[kp].mo, victim, e.Inflictor, base);
		}

		if (coop_points_assist > 0)
		{
			int need = max(1, victim.GetSpawnHealth() * coop_points_assist_minshare / 100);
			int points = max(1, base * coop_points_assist / 100);
			for (int i = 0; i < MAXPLAYERS; i++)
			{
				if (i == kp || !playeringame[i] || rec.dmg[i] < need) continue;
				Score[i] += points;
				Assists[i]++;
				AddPopup(i, points, StringTable.Localize("$COOPPTS_ASSIST"));
			}
		}
	}

	override void PlayerDied(PlayerEvent e)
	{
		int pnum = e.PlayerNumber;
		if (!Active() || pnum < 0 || pnum >= MAXPLAYERS) return;

		Deaths[pnum]++;
		ComboCount[pnum] = 0;
		MultiCount[pnum] = 0;
		int loss = Score[pnum] * clamp(coop_points_deathpenalty, 0, 100) / 100;
		if (loss > 0)
		{
			Score[pnum] -= loss;
			AddPopup(pnum, -loss, StringTable.Localize("$COOPPTS_DIED"));
		}
	}

	// Hand the level's results to the intermission.
	override void WorldUnloaded(WorldEvent e)
	{
		if (e.IsSaveGame || !Active()) return;
		let results = CoopPointsResults(StaticEventHandler.Find("CoopPointsResults"));
		if (results != null) results.Store(self);
	}

	//------------------------------------------------------------------------
	//
	// HUD
	//
	//------------------------------------------------------------------------

	private ui void DrawCentered(Font fnt, int color, double cx, double y, String text, double scale, double alpha = 1.)
	{
		Screen.DrawText(fnt, color, cx - fnt.StringWidth(text) * scale / 2, y, text,
			DTA_ScaleX, scale, DTA_ScaleY, scale, DTA_Alpha, alpha);
	}

	private ui void DrawHitMarker(int pnum, double fractic)
	{
		if (LastHitTic[pnum] == 0) return;

		double life = max(1., hitmarker_time * GameTicRate);
		double age = level.maptime - (LastHitTic[pnum] - 1) + fractic;
		if (age < 0 || age >= life) return;

		// A kill keeps its colour for as long as the marker is up.
		bool kill = LastKillTic[pnum] != 0 && level.maptime - (LastKillTic[pnum] - 1) < life;
		Color col = kill ? hitmarker_killcolor : hitmarker_color;
		int alpha = int(255 * hitmarker_alpha * (1. - age / life));
		if (alpha <= 0) return;

		int vx, vy, vw, vh;
		[vx, vy, vw, vh] = Screen.GetViewWindow();
		double cx = vx + vw / 2.;
		double cy = vy + vh / 2.;
		double unit = max(1., vh / 360.) * hitmarker_size;
		double inner = 4 * unit;
		double outer = 9 * unit;
		double thick = max(1., 1.5 * unit);

		if (hitmarker_style == 2)
		{
			double r = 2.5 * unit;
			Screen.Dim(col, alpha / 255., int(cx - r), int(cy - r), int(r * 2 + 1), int(r * 2 + 1));
			return;
		}

		// Four ticks around the crosshair, either diagonal or straight.
		double first = hitmarker_style == 1 ? 0 : 45;
		for (int i = 0; i < 4; i++)
		{
			double a = first + i * 90;
			double dx = cos(a), dy = sin(a);
			Screen.DrawThickLine(cx + dx * inner, cy + dy * inner, cx + dx * outer, cy + dy * outer, thick, col, alpha);
		}
	}

	private ui void DrawDamageNumbers(int pnum, double fractic)
	{
		double life = max(1., damagenumbers_time * GameTicRate);
		int vx, vy, vw, vh;
		[vx, vy, vw, vh] = Screen.GetViewWindow();
		double scale = max(1., vh / 400.) * damagenumbers_scale;
		Font fnt = smallfont;

		for (int i = 0; i < Numbers.Size(); i++)
		{
			let n = Numbers[i];
			if (n.player != pnum) continue;
			double age = level.maptime - n.tic + fractic;
			if (age < 0 || age >= life) continue;

			bool ok;
			double sx, sy;
			[ok, sx, sy] = Screen.WorldToHud(n.pos + (0, 0, age * 1.2));
			if (!ok) continue;

			// Spread numbers that start in the same place.
			sx += ((i * 37) % 25 - 12) * scale;
			double alpha = min(1., 2. * (1. - age / life));
			String text = String.Format("%d", n.damage);
			Screen.DrawText(fnt, Font.CR_UNTRANSLATED, sx - fnt.StringWidth(text) * scale / 2, sy - fnt.GetHeight() * scale / 2, text,
				DTA_ScaleX, scale, DTA_ScaleY, scale, DTA_Alpha, alpha,
				DTA_FillColor, n.kill ? Color(damagenumbers_killcolor) : Color(damagenumbers_color));
		}
	}

	// Player numbers, best score first.
	clearscope void GetRanking(out Array<int> order) const
	{
		order.Clear();
		for (int i = 0; i < MAXPLAYERS; i++)
		{
			if (!playeringame[i]) continue;
			int at = order.Size();
			for (int j = 0; j < order.Size(); j++)
			{
				if (Score[i] > Score[order[j]])
				{
					at = j;
					break;
				}
			}
			order.Insert(at, i);
		}
	}

	private ui void DrawPoints(int pnum, double fractic)
	{
		double scale = max(1., Screen.GetHeight() / 400.) * coop_points_hudscale;
		Font fnt = smallfont;
		double line = (fnt.GetHeight() + 1) * scale;
		double cx = Screen.GetWidth() / 2.;
		double y = 4 * scale;

		if (coop_points_hud)
		{
			DrawCentered(fnt, Font.CR_GOLD, cx, y, String.Format("%d %s", Score[pnum], StringTable.Localize("$COOPPTS_UNIT")), scale);
			y += line;

			// The combo, with a bar that runs down until the chain breaks.
			double mult = ComboMultiplier(pnum);
			int left = ComboExpire[pnum] - level.maptime;
			if (ComboCount[pnum] > 1 && left > 0)
			{
				DrawCentered(fnt, Font.CR_ORANGE, cx, y, String.Format("%s %d  x%.1f", StringTable.Localize("$COOPPTS_COMBO"), ComboCount[pnum], mult), scale);
				y += line;
				double total = max(1., coop_points_combo_time * GameTicRate);
				double frac = clamp((left - fractic) / total, 0., 1.);
				int w = int(60 * scale);
				int h = max(1, int(2 * scale));
				Screen.Dim("000000", 0.5, int(cx - w / 2), int(y), w, h);
				Screen.Dim("FF9020", 0.9, int(cx - w / 2), int(y), int(w * frac), h);
				y += h + 2 * scale;
			}
		}

		if (coop_points_popups)
		{
			int shown = 0;
			for (int i = Popups.Size() - 1; i >= 0 && shown < MAX_POPUPS; i--)
			{
				let p = Popups[i];
				if (p.player != pnum) continue;
				double age = level.maptime - p.tic + fractic;
				if (age >= POPUP_TICS) continue;

				double alpha = min(1., (POPUP_TICS - age) / 20.);
				String text = p.points >= 0 ? String.Format("+%d", p.points) : String.Format("%d", p.points);
				if (p.text.Length() > 0) text.AppendFormat("  %s", p.text);
				DrawCentered(fnt, p.points >= 0 ? Font.CR_WHITE : Font.CR_RED, cx, y, text, scale * 0.85, alpha);
				y += line * 0.85;
				shown++;
			}
		}

		// The ranking: always, or while the scoreboard key is held or the player is dead.
		let pl = players[pnum];
		bool ranking = coop_points_ranking == 2
			|| (coop_points_ranking == 1 && ((pl.cmd.buttons & BT_SHOWSCORES) || pl.health <= 0));
		if (ranking)
		{
			Array<int> order;
			GetRanking(order);
			y += 4 * scale;
			double rs = scale * 0.85;
			double rline = (fnt.GetHeight() + 2) * rs;
			int w = int(150 * rs);
			int x = int(cx - w / 2);
			Screen.Dim("000000", 0.5, x - int(4 * rs), int(y - 2 * rs), w + int(8 * rs), int(rline * order.Size() + 4 * rs));
			for (int i = 0; i < order.Size(); i++)
			{
				int p = order[i];
				int sq = int(fnt.GetHeight() * rs);
				Screen.Dim(players[p].GetDisplayColor(), 1., x, int(y), sq, sq);
				Screen.DrawText(fnt, p == pnum ? Font.CR_GOLD : Font.CR_WHITE, x + sq + 4 * rs, y,
					String.Format("%d. %s", i + 1, players[p].GetUserName(16)), DTA_ScaleX, rs, DTA_ScaleY, rs);
				String pts = String.Format("%d", Score[p]);
				Screen.DrawText(fnt, p == pnum ? Font.CR_GOLD : Font.CR_WHITE, x + w - fnt.StringWidth(pts) * rs, y, pts, DTA_ScaleX, rs, DTA_ScaleY, rs);
				y += rline;
			}
		}
	}

	override void RenderOverlay(RenderEvent e)
	{
		if (gamestate != GS_LEVEL) return;
		int pnum = consoleplayer;
		if (pnum < 0 || pnum >= MAXPLAYERS || players[pnum].mo == null) return;

		if (damagenumbers && !automapactive) DrawDamageNumbers(pnum, e.FracTic);
		if (hitmarker && !automapactive) DrawHitMarker(pnum, e.FracTic);
		if (Active()) DrawPoints(pnum, e.FracTic);
	}
}

//----------------------------------------------------------------------------
//
// Keeps the results of the level that was just finished, so that the
// intermission can show them.
//
//----------------------------------------------------------------------------

class CoopPointsResults : StaticEventHandler
{
	bool Valid;
	bool InGame[MAXPLAYERS];
	String Names[MAXPLAYERS];
	Color Colors[MAXPLAYERS];
	int Score[MAXPLAYERS];
	int Kills[MAXPLAYERS];
	int Assists[MAXPLAYERS];
	int Deaths[MAXPLAYERS];
	int BestCombo[MAXPLAYERS];
	int BestMulti[MAXPLAYERS];
	int LongestShot[MAXPLAYERS];

	void Store(CoopPointsHandler h)
	{
		Valid = true;
		for (int i = 0; i < MAXPLAYERS; i++)
		{
			InGame[i] = playeringame[i];
			if (!InGame[i]) continue;
			Names[i] = players[i].GetUserName(16);
			Colors[i] = players[i].GetDisplayColor();
			Score[i] = h.Score[i];
			Kills[i] = h.Kills[i];
			Assists[i] = h.Assists[i];
			Deaths[i] = h.Deaths[i];
			BestCombo[i] = h.BestCombo[i];
			BestMulti[i] = h.BestMulti[i];
			LongestShot[i] = h.LongestShot[i];
		}
	}

	// A new level starts with a clean sheet.
	override void WorldLoaded(WorldEvent e)
	{
		if (!e.IsSaveGame && !e.IsReopen) Valid = false;
	}

	// Who has the most of something. -1 if nobody has any.
	private clearscope int Best(int what) const
	{
		int best = -1, bestval = 0;
		for (int i = 0; i < MAXPLAYERS; i++)
		{
			if (!InGame[i]) continue;
			int v = what == 0 ? Score[i] : what == 1 ? BestCombo[i] : what == 2 ? LongestShot[i] : what == 3 ? Assists[i] : BestMulti[i];
			if (v > bestval)
			{
				best = i;
				bestval = v;
			}
		}
		return best;
	}

	// Draws the ranking and the awards between x1 and x2, starting at y.
	// Returns the y below it.
	static ui double DrawResults(Font fnt, double scale, double x1, double x2, double y)
	{
		let r = CoopPointsResults(StaticEventHandler.Find("CoopPointsResults"));
		if (r == null || !r.Valid) return y;

		double line = (fnt.GetHeight() + 2) * scale;
		Screen.DrawText(fnt, Font.CR_GOLD, x1, y, StringTable.Localize("$COOPPTS_RESULTS"), DTA_ScaleX, scale, DTA_ScaleY, scale);
		y += line * 1.2;

		// Best score first.
		Array<int> order;
		for (int i = 0; i < MAXPLAYERS; i++)
		{
			if (!r.InGame[i]) continue;
			int at = order.Size();
			for (int j = 0; j < order.Size(); j++)
			{
				if (r.Score[i] > r.Score[order[j]])
				{
					at = j;
					break;
				}
			}
			order.Insert(at, i);
		}
		for (int i = 0; i < order.Size(); i++)
		{
			int p = order[i];
			int sq = int(fnt.GetHeight() * scale);
			Screen.Dim(r.Colors[p], 1., int(x1), int(y), sq, sq);
			int col = i == 0 ? Font.CR_GOLD : Font.CR_WHITE;
			Screen.DrawText(fnt, col, x1 + sq + 4 * scale, y, String.Format("%d. %s", i + 1, r.Names[p]), DTA_ScaleX, scale, DTA_ScaleY, scale);
			String pts = String.Format("%d", r.Score[p]);
			Screen.DrawText(fnt, col, x2 - fnt.StringWidth(pts) * scale, y, pts, DTA_ScaleX, scale, DTA_ScaleY, scale);
			y += line;

			// How they got there, in smaller print.
			double ds = scale * 0.8;
			String detail = String.Format(StringTable.Localize("$COOPPTS_RESULTLINE"), r.Kills[p], r.Assists[p], r.Deaths[p]);
			Screen.DrawText(fnt, Font.CR_DARKGRAY, x1 + sq + 4 * scale, y, detail, DTA_ScaleX, ds, DTA_ScaleY, ds);
			y += line * 0.9;
		}

		// Awards.
		y += line * 0.4;
		double as = scale * 0.85;
		int p = r.Best(1);
		if (p >= 0 && r.BestCombo[p] > 1)
		{
			Screen.DrawText(fnt, Font.CR_ORANGE, x1, y, String.Format(StringTable.Localize("$COOPPTS_AWARD_COMBO"), r.BestCombo[p], r.Names[p]), DTA_ScaleX, as, DTA_ScaleY, as);
			y += line * 0.85;
		}
		p = r.Best(4);
		if (p >= 0 && r.BestMulti[p] > 1)
		{
			Screen.DrawText(fnt, Font.CR_ORANGE, x1, y, String.Format(StringTable.Localize("$COOPPTS_AWARD_MULTI"), r.BestMulti[p], r.Names[p]), DTA_ScaleX, as, DTA_ScaleY, as);
			y += line * 0.85;
		}
		p = r.Best(2);
		if (p >= 0)
		{
			Screen.DrawText(fnt, Font.CR_ORANGE, x1, y, String.Format(StringTable.Localize("$COOPPTS_AWARD_SHOT"), r.LongestShot[p] / 32, r.Names[p]), DTA_ScaleX, as, DTA_ScaleY, as);
			y += line * 0.85;
		}
		p = r.Best(3);
		if (p >= 0)
		{
			Screen.DrawText(fnt, Font.CR_ORANGE, x1, y, String.Format(StringTable.Localize("$COOPPTS_AWARD_ASSISTS"), r.Assists[p], r.Names[p]), DTA_ScaleX, as, DTA_ScaleY, as);
			y += line * 0.85;
		}
		return y;
	}
}
