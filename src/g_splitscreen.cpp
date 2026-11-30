/*
** g_splitscreen.cpp
** gzdoom-plus: local split-screen co-op for up to four players.
**
** See g_splitscreen.h for the general idea.
*/

#include "g_splitscreen.h"

#include "doomdef.h"
#include "doomstat.h"
#include "d_player.h"
#include "d_net.h"
#include "d_protocol.h"
#include "d_netinf.h"
#include "d_event.h"
#include "g_game.h"
#include "g_levellocals.h"
#include "events.h"
#include "c_buttons.h"
#include "c_cvars.h"
#include "c_dispatch.h"
#include "m_joy.h"
#include "i_net.h"
#include "i_protocol.h"
#include "r_utility.h"
#include "r_state.h"
#include "r_data/r_translate.h"
#include "v_video.h"
#include "intrect.h"
#include "printf.h"
#include "am_map.h"
#include "g_statusbar/sbar.h"
#include "d_main.h"

// Input state that belongs to one local player. These are all plain globals
// elsewhere in the engine.
extern int turnheld;
extern float mousex, mousey;
extern bool sendturn180;
extern bool SendLand;
extern const AActor *SendItemUse, *SendItemDrop;
extern int SendItemDropAmount;
extern bool setsizeneeded;

void G_BuildTiccmd(usercmd_t *cmd);

// CVARs ----------------------------------------------------------------------

CUSTOM_CVAR(Int, splitscreen, 1, CVAR_ARCHIVE | CVAR_GLOBALCONFIG | CVAR_NOINITCALL)
{
	if (self < 1) self = 1;
	else if (self > MAXSPLITPLAYERS) self = MAXSPLITPLAYERS;
}

// How to split the screen for two players: 0 = top/bottom, 1 = side by side.
CVAR(Int, splitscreen_layout, 0, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)

// If set, the first player uses keyboard and mouse and the controllers are
// handed to players 2 and up. Otherwise the first controller is player 1's.
CVAR(Bool, splitscreen_keyboard, false, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)

// Every player gets their own copy of each pickup. This turns the engine's
// own "local items" co-op rule on for split-screen games.
EXTERN_CVAR(Int, dmflags3)

static void ApplyLocalItems();

CUSTOM_CVAR(Bool, splitscreen_localitems, true, CVAR_ARCHIVE | CVAR_GLOBALCONFIG | CVAR_NOINITCALL)
{
	ApplyLocalItems();
}

// State ----------------------------------------------------------------------

struct FSplitInputContext
{
	TArray<FButtonStatus> Buttons;
	int TurnHeld = 0;
	float MouseX = 0, MouseY = 0;
	bool SendTurn180 = false;
	bool SendLand = false;
	const AActor *SendItemUse = nullptr;
	const AActor *SendItemDrop = nullptr;
	int SendItemDropAmount = 0;
	angle_t ViewAngle = 0;
	int ViewPitch = 0;
	bool KeyboardTurner = false;
	bool AutomapActive = false;	// every player opens and closes their own automap
	bool ViewActive = true;

	void Clear()
	{
		ButtonMap::ResetStates(Buttons);
		for (auto &btn : Buttons) btn.Reset();
		TurnHeld = 0;
		MouseX = MouseY = 0;
		SendTurn180 = SendLand = false;
		SendItemUse = SendItemDrop = nullptr;
		SendItemDropAmount = 0;
		ViewAngle = 0;
		ViewPitch = 0;
		KeyboardTurner = false;
		AutomapActive = false;
		ViewActive = true;
	}
};

struct FSplitCommands
{
	usercmd_t Cmds[LOCALCMDTICS] = {};
	int CmdTic[LOCALCMDTICS];
	TArray<uint8_t> Events[LOCALCMDTICS];
	TArray<uint8_t> Pending;

	void Clear()
	{
		for (int i = 0; i < LOCALCMDTICS; ++i)
		{
			CmdTic[i] = -1;
			Events[i].Clear();
		}
		Pending.Clear();
	}
};

static int NumLocal = 1;
static int LocalPnum[MAXSPLITPLAYERS] = { 0, -1, -1, -1 };
static int CurContext = 0;
static FSplitInputContext Contexts[MAXSPLITPLAYERS];
static FSplitCommands Commands[MAXSPLITPLAYERS];

static bool ViewActive = false;
static int ViewX, ViewY, ViewW, ViewH;

// Default looks for the extra players. Player 1 keeps the user's own settings.
static const char *const DefaultColors[MAXSPLITPLAYERS] = { nullptr, "40 60 ff", "ff 30 30", "ff d0 20" };

//==========================================================================
//
// Local players
//
//==========================================================================

int SplitScreen_NumPlayers()
{
	return NumLocal;
}

int SplitScreen_PlayerNum(int local)
{
	return (local >= 0 && local < NumLocal) ? LocalPnum[local] : -1;
}

bool SplitScreen_IsLocalPlayer(int pnum)
{
	for (int i = 0; i < NumLocal; ++i)
	{
		if (LocalPnum[i] == pnum) return true;
	}
	return false;
}

static int WantedPlayers()
{
	if (netgame || demoplayback || demorecording) return 1;
	return clamp<int>(splitscreen, 1, MAXSPLITPLAYERS);
}

static void ApplyLocalItems()
{
	if (NumLocal > 1 && !netgame)
	{
		const int flags = dmflags3;
		const int wanted = splitscreen_localitems ? (flags | DF3_LOCAL_ITEMS) : (flags & ~DF3_LOCAL_ITEMS);
		if (wanted != flags) dmflags3 = wanted;
	}
}

//==========================================================================
//
// Contexts
//
//==========================================================================

static void SaveContext(FSplitInputContext &ctx)
{
	buttonMap.SaveState(ctx.Buttons);
	ctx.TurnHeld = turnheld;
	ctx.MouseX = mousex;
	ctx.MouseY = mousey;
	ctx.SendTurn180 = sendturn180;
	ctx.SendLand = SendLand;
	ctx.SendItemUse = SendItemUse;
	ctx.SendItemDrop = SendItemDrop;
	ctx.SendItemDropAmount = SendItemDropAmount;
	ctx.ViewAngle = LocalViewAngle;
	ctx.ViewPitch = LocalViewPitch;
	ctx.KeyboardTurner = LocalKeyboardTurner;
	ctx.AutomapActive = automapactive;
	ctx.ViewActive = viewactive;
}

static void LoadContext(const FSplitInputContext &ctx)
{
	buttonMap.LoadState(ctx.Buttons);
	turnheld = ctx.TurnHeld;
	mousex = ctx.MouseX;
	mousey = ctx.MouseY;
	sendturn180 = ctx.SendTurn180;
	SendLand = ctx.SendLand;
	SendItemUse = ctx.SendItemUse;
	SendItemDrop = ctx.SendItemDrop;
	SendItemDropAmount = ctx.SendItemDropAmount;
	LocalViewAngle = ctx.ViewAngle;
	LocalViewPitch = ctx.ViewPitch;
	LocalKeyboardTurner = ctx.KeyboardTurner;
	automapactive = ctx.AutomapActive;
	viewactive = ctx.ViewActive;
}

int SplitScreen_CurrentContext()
{
	return CurContext;
}

void SplitScreen_SetContext(int local)
{
	if (local < 0 || local >= NumLocal) local = 0;
	if (local == CurContext) return;

	SaveContext(Contexts[CurContext]);
	LoadContext(Contexts[local]);
	CurContext = local;
	consoleplayer = LocalPnum[local];
	if (primaryLevel != nullptr && primaryLevel->automap != nullptr)
	{
		primaryLevel->automap->SelectView(local);
	}
	ST_SelectSplitStatusBar(local, false);
}

//==========================================================================
//
// Messages
//
//==========================================================================

static int MessageTarget = -1;
static int MessageTargetTic = -1;

void SplitScreen_NoteLocalView(int pnum)
{
	MessageTarget = -1;
	for (int i = 0; i < NumLocal; ++i)
	{
		if (LocalPnum[i] == pnum)
		{
			MessageTarget = i;
			MessageTargetTic = gametic;
			break;
		}
	}
}

int SplitScreen_TakeMessageTarget()
{
	// A note is only good for what gets printed right after it.
	const int target = (MessageTargetTic == gametic && MessageTarget < NumLocal) ? MessageTarget : -1;
	MessageTarget = -1;
	return target;
}

void SplitScreen_TickStatusBars()
{
	for (int local = 1; local < NumLocal; ++local)
	{
		FSplitContextScope scope(local);
		if (ST_SelectSplitStatusBar(local, false) && StatusBar != nullptr)
		{
			StatusBar->CallTick();
		}
	}
}

// A fresh set of released buttons, with the same handlers as the real map.
static void InitContext(int local)
{
	auto &ctx = Contexts[local];
	buttonMap.SaveState(ctx.Buttons);
	ctx.Clear();
	Commands[local].Clear();
}

// The engine releases all buttons when a menu opens, the window loses focus
// and so on. Do the same for the players that are not currently swapped in.
static void ResetInactiveButtons()
{
	for (int i = 0; i < NumLocal; ++i)
	{
		if (i != CurContext) ButtonMap::ResetStates(Contexts[i].Buttons);
	}
}

//==========================================================================
//
// Controllers
//
//==========================================================================

static int LocalForSlot(int slot)
{
	if (slot < 0 || NumLocal <= 1) return 0;
	const int local = slot + (splitscreen_keyboard ? 1 : 0);
	return local < NumLocal ? local : 0;
}

// Only the controllers of the player that is swapped in contribute axes.
static bool SlotFilter(int slot)
{
	return NumLocal <= 1 || LocalForSlot(slot) == CurContext;
}

int SplitScreen_LocalForEvent(const event_t *ev)
{
	if (NumLocal <= 1 || ev->device <= 0) return 0;
	if (ev->type != EV_KeyDown && ev->type != EV_KeyUp) return 0;
	return LocalForSlot(ev->device - 1);
}

static void InstallHooks()
{
	Joy_SlotFilter = SlotFilter;
	ButtonMap::ResetHook = ResetInactiveButtons;
}

//==========================================================================
//
// Players joining and leaving
//
//==========================================================================

static void SetupUserInfo(int local, int pnum)
{
	// Start from player 1's settings, then give the new player a name and
	// colour of their own.
	FString info = D_GetUserInfoStrings(LocalPnum[0], false);
	info.AppendFormat("\\name\\Player %d\\color\\%s", local + 1, DefaultColors[local]);

	TArray<uint8_t> buffer(info.Len() + 1, true);
	memcpy(buffer.Data(), info.GetChars(), info.Len() + 1);
	TArrayView<uint8_t> stream(buffer.Data(), buffer.Size());
	players[pnum].userinfo.Reset(pnum);
	D_ReadUserInfoStrings(pnum, stream, false);
	R_BuildPlayerTranslation(pnum);
}

static int FindFreePlayer()
{
	for (int i = 0; i < (int)MAXPLAYERS; ++i)
	{
		if (!playeringame[i]) return i;
	}
	return -1;
}

static void ResetLocals()
{
	SplitScreen_SetContext(0);
	NumLocal = 1;
	LocalPnum[0] = consoleplayer;
	for (int i = 1; i < MAXSPLITPLAYERS; ++i) LocalPnum[i] = -1;
	CurContext = 0;
}

void SplitScreen_NewGame(bool playable)
{
	InstallHooks();
	ResetLocals();
	if (!playable) return;

	const int wanted = WantedPlayers();
	while (NumLocal < wanted)
	{
		const int pnum = FindFreePlayer();
		if (pnum < 0) break;

		const int local = NumLocal;
		LocalPnum[local] = pnum;
		SetupUserInfo(local, pnum);
		playeringame[pnum] = true;
		InitContext(local);
		++NumLocal;
	}
	if (NumLocal > 1)
	{
		multiplayer = true;	// co-op rules: player starts 2-4, respawning, shared keys
		ApplyLocalItems();
	}
}

// A human player that nobody controls can only be a split-screen player from
// a savegame. (Split-screen does not exist in network games.)
static int FindOrphanPlayer()
{
	for (int i = 0; i < (int)MAXPLAYERS; ++i)
	{
		if (playeringame[i] && players[i].Bot == nullptr && !SplitScreen_IsLocalPlayer(i)) return i;
	}
	return -1;
}

static bool AdoptPlayer(int pnum)
{
	const int local = NumLocal;
	LocalPnum[local] = pnum;
	InitContext(local);
	++NumLocal;
	multiplayer = true;
	ApplyLocalItems();
	buttonMap.ResetButtonStates();
	return true;
}

static bool AddPlayer()
{
	const int orphan = FindOrphanPlayer();
	if (orphan >= 0) return AdoptPlayer(orphan);

	const int pnum = FindFreePlayer();
	if (pnum < 0) return false;

	const int local = NumLocal;
	LocalPnum[local] = pnum;
	SetupUserInfo(local, pnum);
	InitContext(local);
	++NumLocal;

	// From here on this works like a bot joining.
	multiplayer = true;
	playeringame[pnum] = true;
	players[pnum].mo = nullptr;
	players[pnum].playerstate = PST_ENTER;
	Printf("%s joined the game\n", players[pnum].userinfo.GetName());
	primaryLevel->DoReborn(pnum);
	primaryLevel->localEventManager->PlayerEntered(pnum, false);
	ApplyLocalItems();
	buttonMap.ResetButtonStates();
	return true;
}

static void PopPlayer(int pnum)
{
	if (pnum >= 0 && playeringame[pnum])
	{
		if (players[pnum].mo != nullptr)
		{
			G_DoPlayerPop(pnum);
		}
		else
		{
			playeringame[pnum] = false;
		}
	}
}

static void RemovePlayer()
{
	SplitScreen_SetContext(0);
	const int local = NumLocal - 1;
	const int pnum = LocalPnum[local];
	--NumLocal;
	LocalPnum[local] = -1;
	PopPlayer(pnum);
	buttonMap.ResetButtonStates();

	// Back to single player rules once nobody else is left.
	int ingame = 0;
	for (int i = 0; i < (int)MAXPLAYERS; ++i) ingame += playeringame[i];
	if (ingame <= 1 && !netgame) multiplayer = false;
}

void SplitScreen_UpdatePlayers()
{
	if (gamestate != GS_LEVEL || gameaction != ga_nothing || !usergame) return;

	const int wanted = WantedPlayers();
	while (NumLocal < wanted)
	{
		if (!AddPlayer()) break;
	}
	while (NumLocal > wanted)
	{
		RemovePlayer();
	}

	// A savegame can hold more players than there are now.
	if (!netgame)
	{
		for (int orphan = FindOrphanPlayer(); orphan >= 0; orphan = FindOrphanPlayer())
		{
			PopPlayer(orphan);
			if (playeringame[orphan]) break;
		}
	}
}

//==========================================================================
//
// Commands
//
//==========================================================================

uint8_t *SplitScreen_CaptureNetBytes(size_t bytes)
{
	if (CurContext == 0) return nullptr;

	auto &pending = Commands[CurContext].Pending;
	const unsigned start = pending.Reserve((unsigned)bytes);
	return &pending[start];
}

void SplitScreen_BuildTiccmds(int tic)
{
	if (NumLocal <= 1) return;

	const int index = tic % LOCALCMDTICS;
	for (int local = 1; local < NumLocal; ++local)
	{
		FSplitContextScope scope(local);
		auto &cmds = Commands[local];

		G_BuildTiccmd(&cmds.Cmds[index]);
		cmds.CmdTic[index] = tic;
		cmds.Events[index] = cmds.Pending;
		cmds.Pending.Clear();
	}
}

void SplitScreen_RunTiccmds(int tic)
{
	if (NumLocal <= 1) return;

	const int index = tic % LOCALCMDTICS;
	for (int local = 1; local < NumLocal; ++local)
	{
		const int pnum = LocalPnum[local];
		if (pnum < 0 || !playeringame[pnum]) continue;

		auto &cmds = Commands[local];
		player_t &player = players[pnum];
		player.oldbuttons = player.cmd.buttons;

		if (cmds.CmdTic[index] != tic)
		{
			// Nothing was read for this tic (level change, pause, ...).
			const int running = player.cmd.buttons & BT_RUN;
			player.cmd = {};
			player.cmd.buttons = running;
			continue;
		}

		auto &events = cmds.Events[index];
		if (events.Size() > 0)
		{
			TArrayView<uint8_t> stream(events.Data(), events.Size());
			while (stream.Size() > 0)
			{
				Net_DoCommand(ReadInt8(stream), stream, pnum);
			}
			events.Clear();
		}
		player.cmd = cmds.Cmds[index];
		cmds.CmdTic[index] = -1;
	}
}

//==========================================================================
//
// Rendering
//
//==========================================================================

bool SplitScreen_ShouldRender()
{
	return NumLocal > 1 && gamestate == GS_LEVEL && screen != nullptr && V_IsHardwareRenderer();
}

void SplitScreen_GetViewRect(int local, int &x, int &y, int &w, int &h)
{
	const int sw = screen->GetWidth();
	const int sh = screen->GetHeight();

	if (NumLocal == 2)
	{
		if (splitscreen_layout == 1)
		{
			w = sw / 2;
			h = sh;
			x = local * w;
			y = 0;
		}
		else
		{
			w = sw;
			h = sh / 2;
			x = 0;
			y = local * h;
		}
	}
	else
	{
		w = sw / 2;
		h = sh / 2;
		x = (local & 1) * w;
		y = (local >> 1) * h;
	}
}

void SplitScreen_SetView(int local, bool scene)
{
	SplitScreen_GetViewRect(local, ViewX, ViewY, ViewW, ViewH);
	ViewActive = true;

	// The view window is the whole split view, as in fullscreen HUD mode.
	R_SetWindow(r_viewpoint, r_viewwindow, 11, ViewW, ViewH, ViewH);
	setsizeneeded = false;

	// The scene is drawn in screen space. The HUD is drawn into a 2D canvas
	// that has the size of the view and is moved into place as a whole.
	viewwindowx = scene ? ViewX : 0;
	viewwindowy = scene ? ViewY : 0;
}

void SplitScreen_ClearView()
{
	if (ViewActive)
	{
		ViewActive = false;
		setsizeneeded = true;
	}
}

bool SplitScreen_GetSceneRect(IntRect &rect)
{
	if (!ViewActive) return false;

	rect.left = ViewX;
	rect.top = screen->GetHeight() - (ViewY + ViewH);
	rect.width = ViewW;
	rect.height = ViewH;
	return true;
}

bool SplitScreen_GetViewSize(int &w, int &h)
{
	if (!ViewActive) return false;
	w = ViewW;
	h = ViewH;
	return true;
}

//==========================================================================
//
// Console
//
//==========================================================================

CCMD(splitscreen_info)
{
	Printf("%d local player(s), %d wanted\n", NumLocal, WantedPlayers());
	for (int i = 0; i < NumLocal; ++i)
	{
		const player_t &p = players[LocalPnum[i]];
		Printf("  Local player %d: player slot %d (%s), health %d\n", i + 1, LocalPnum[i], p.userinfo.GetName(), p.health);
	}
}

// Runs a console command as one of the local players, for example
// "splitscreen_cmd 2 +attack". Handy for scripts and for testing without
// a full set of controllers.
CCMD(splitscreen_cmd)
{
	if (argv.argc() < 3)
	{
		Printf("Usage: splitscreen_cmd <player 1-%d> <command>\n", MAXSPLITPLAYERS);
		return;
	}
	const int local = atoi(argv[1]) - 1;
	if (local < 0 || local >= NumLocal)
	{
		Printf("There is no local player %d\n", local + 1);
		return;
	}

	FString command;
	for (int i = 2; i < argv.argc(); ++i)
	{
		if (i > 2) command << ' ';
		command << argv[i];
	}
	FSplitContextScope scope(local);
	AddCommandString(command.GetChars());
}
