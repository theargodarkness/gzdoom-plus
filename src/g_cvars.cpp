/*
 ** g_cvars.cpp
 ** collects all the CVARs that were scattered all across the code before
 **
 **---------------------------------------------------------------------------
 ** Copyright 1998-2016 Randy Heit
 ** Copyright 2003-2018 Christoph Oelckers
 ** All rights reserved.
 **
 ** Redistribution and use in source and binary forms, with or without
 ** modification, are permitted provided that the following conditions
 ** are met:
 **
 ** 1. Redistributions of source code must retain the above copyright
 **    notice, this list of conditions and the following disclaimer.
 ** 2. Redistributions in binary form must reproduce the above copyright
 **    notice, this list of conditions and the following disclaimer in the
 **    documentation and/or other materials provided with the distribution.
 ** 3. The name of the author may not be used to endorse or promote products
 **    derived from this software without specific prior written permission.
 **
 ** THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 ** IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
 ** OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
 ** IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, INDIRECT,
 ** INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
 ** NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 ** DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 ** THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 ** (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 ** THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 **---------------------------------------------------------------------------
 **
 */

#include "c_cvars.h"
#include "g_levellocals.h"
#include "g_game.h"
#include "gstrings.h"
#include "i_system.h"
#include "v_font.h"
#include "utf8.h"
#include "gi.h"
#include "i_interface.h"

void I_UpdateWindowTitle();

CVAR (Bool, cl_spreaddecals, true, CVAR_ARCHIVE)
CVAR(Bool, var_pushers, true, CVAR_SERVERINFO);
CVAR(Bool, gl_cachenodes, true, CVAR_ARCHIVE|CVAR_GLOBALCONFIG)
CVAR(Float, gl_cachetime, 0.6f, CVAR_ARCHIVE|CVAR_GLOBALCONFIG)
CVAR(Bool, alwaysapplydmflags, false, CVAR_SERVERINFO);

// [RH] Feature control cvars
CVAR(Bool, var_friction, true, CVAR_SERVERINFO);

CUSTOM_CVAR (Int, turnspeedwalkfast, 640, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self <= 0) self = 1;
}
CUSTOM_CVAR (Int, turnspeedsprintfast, 1280, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self <= 0) self = 1;
}
CUSTOM_CVAR (Int, turnspeedwalkslow, 320, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self <= 0) self = 1;
}
CUSTOM_CVAR (Int, turnspeedsprintslow, 320, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self <= 0) self = 1;
}



CUSTOM_CVAR (Bool, gl_lights, true, CVAR_ARCHIVE | CVAR_GLOBALCONFIG | CVAR_NOINITCALL)
{
	for (auto Level : AllLevels())
	{
		if (self) Level->RecreateAllAttachedLights();
		else Level->DeleteAllAttachedLights();
	}
}

CUSTOM_CVAR(Int, sv_corpsequeuesize, 64, CVAR_ARCHIVE|CVAR_SERVERINFO|CVAR_NOINITCALL)
{
	if (self > 0)
	{
		for (auto Level : AllLevels())
		{
			auto &corpsequeue = Level->CorpseQueue;
			while (corpsequeue.Size() > (unsigned)self)
			{
				AActor *corpse = corpsequeue[0];
				if (corpse) corpse->Destroy();
				corpsequeue.Delete(0);
			}
		}
	}
}

CUSTOM_CVAR (Int, cl_maxdecals, 1024, CVAR_ARCHIVE|CVAR_NOINITCALL)
{
	if (self < 0)
	{
		self = 0;
	}
	else for (auto Level : AllLevels())
	{
		while (Level->ImpactDecalCount > self)
		{
			DThinker *thinker = Level->FirstThinker(STAT_AUTODECAL);
			if (thinker != NULL)
			{
				thinker->Destroy();
				Level->ImpactDecalCount--;
			}
		}
	}
}


// [BC] Allow the maximum number of particles to be specified by a cvar (so people
// with lots of nice hardware can have lots of particles!).
CUSTOM_CVAR(Int, r_maxparticles, 4000, CVAR_ARCHIVE | CVAR_NOINITCALL)
{
	if (self == 0)
		self = 4000;
	else if (self > 65535)
		self = 65535;
	else if (self < 100)
		self = 100;

	if (gamestate != GS_STARTUP)
	{
		for (auto Level : AllLevels())
		{
			P_InitParticles(Level);
		}
	}
}

CUSTOM_CVAR(Float, teamdamage, 0.f, CVAR_SERVERINFO | CVAR_NOINITCALL)
{
	for (auto Level : AllLevels())
	{
		Level->teamdamage = self;
	}
}

CVAR(Float, cl_scaleweaponfov, 1.0f, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)

//==========================================================================
//
// gzdoom-plus: co-op points
//
// A friendly competition inside co-op: kills earn points, depending on what
// was killed and how. Points are counted per level. The rules are in
// wadsrc/static/zscript/cooppoints.zs.
//
//==========================================================================

CVAR(Bool, coop_points, true, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Points for a kill: the monster's starting health times this.
CVAR(Float, coop_points_basescale, 0.5f, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Float, coop_points_bossmult, 1.5f, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Bonuses, in percent of the kill's base points. 0 turns one off.
CVAR(Int, coop_points_longshot_dist, 1024, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_longshot_bonus, 50, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_pointblank_dist, 128, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_pointblank_bonus, 25, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_melee_bonus, 100, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_barrel_bonus, 50, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_overkill_bonus, 25, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Kills in quick succession: a fixed bonus for every kill after the first.
CVAR(Float, coop_points_multikill_time, 1.5f, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_multikill_bonus, 25, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Combo: every kill within the time limit of the last raises the multiplier.
CVAR(Float, coop_points_combo_time, 4.f, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Float, coop_points_combo_step, 0.1f, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Float, coop_points_combo_max, 3.f, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Assists: percent of the base points, for players who did at least
// 'minshare' percent of the monster's health in damage without killing it.
CVAR(Int, coop_points_assist, 40, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Int, coop_points_assist_minshare, 25, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Dying costs this many percent of the player's points.
CVAR(Int, coop_points_deathpenalty, 10, CVAR_SERVERINFO | CVAR_ARCHIVE)

// Presentation.
CVAR(Bool, coop_points_hud, true, CVAR_ARCHIVE)
CVAR(Bool, coop_points_popups, true, CVAR_ARCHIVE)
CVAR(Int, coop_points_ranking, 1, CVAR_ARCHIVE)		// 0 = never, 1 = while the scoreboard key is held, 2 = always
CUSTOM_CVAR(Float, coop_points_hudscale, 1.f, CVAR_ARCHIVE)
{
	if (self < 0.5f) self = 0.5f;
	else if (self > 3.f) self = 3.f;
}

//==========================================================================
//
// gzdoom-plus: hit markers
//
//==========================================================================

CVAR(Bool, hitmarker, true, CVAR_ARCHIVE)
CVAR(Int, hitmarker_style, 0, CVAR_ARCHIVE)			// 0 = diagonal ticks, 1 = straight ticks, 2 = dot
CVAR(Color, hitmarker_color, 0xffffff, CVAR_ARCHIVE)
CVAR(Color, hitmarker_killcolor, 0xff3020, CVAR_ARCHIVE)
CUSTOM_CVAR(Float, hitmarker_size, 1.f, CVAR_ARCHIVE)
{
	if (self < 0.25f) self = 0.25f;
	else if (self > 4.f) self = 4.f;
}
CUSTOM_CVAR(Float, hitmarker_time, 0.25f, CVAR_ARCHIVE)	// seconds
{
	if (self < 0.05f) self = 0.05f;
	else if (self > 2.f) self = 2.f;
}
CUSTOM_CVAR(Float, hitmarker_alpha, 0.9f, CVAR_ARCHIVE)
{
	if (self < 0.1f) self = 0.1f;
	else if (self > 1.f) self = 1.f;
}
CVAR(Bool, hitmarker_sound, true, CVAR_ARCHIVE)
CUSTOM_CVAR(Float, hitmarker_volume, 0.5f, CVAR_ARCHIVE)
{
	if (self < 0.f) self = 0.f;
	else if (self > 1.f) self = 1.f;
}

CVAR(Bool, damagenumbers, true, CVAR_ARCHIVE)
CVAR(Color, damagenumbers_color, 0xffe060, CVAR_ARCHIVE)
CVAR(Color, damagenumbers_killcolor, 0xff3020, CVAR_ARCHIVE)
CUSTOM_CVAR(Float, damagenumbers_scale, 1.f, CVAR_ARCHIVE)
{
	if (self < 0.5f) self = 0.5f;
	else if (self > 4.f) self = 4.f;
}
CUSTOM_CVAR(Float, damagenumbers_time, 0.8f, CVAR_ARCHIVE)	// seconds
{
	if (self < 0.2f) self = 0.2f;
	else if (self > 3.f) self = 3.f;
}

//==========================================================================
//
// gzdoom-plus: co-op revive
//
// A player who dies in co-op stays down where they fell until a team mate
// revives them, instead of respawning at the start of the level.
// The rules are in wadsrc/static/zscript/cooprevive.zs.
//
//==========================================================================

CVAR(Bool, coop_revive, true, CVAR_SERVERINFO | CVAR_ARCHIVE)
CVAR(Float, coop_revive_time, 3.f, CVAR_SERVERINFO | CVAR_ARCHIVE)			// seconds of holding Use
CVAR(Int, coop_revive_range, 80, CVAR_SERVERINFO | CVAR_ARCHIVE)				// map units
CVAR(Int, coop_revive_health, 50, CVAR_SERVERINFO | CVAR_ARCHIVE)			// percent of full health after a revive
CVAR(Int, coop_revive_respawntime, 30, CVAR_SERVERINFO | CVAR_ARCHIVE)		// seconds until a downed player may respawn anyway. -1 = never
CVAR(Int, coop_points_revive, 100, CVAR_SERVERINFO | CVAR_ARCHIVE)			// co-op points for reviving someone
