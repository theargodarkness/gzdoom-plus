/*
** g_splitscreen.h
** gzdoom-plus: local split-screen co-op for up to four players.
**
** Local players beyond the first occupy regular player slots, much like
** bots do, except that their commands come from game controllers.
**
** Large parts of the engine assume one local player (consoleplayer, one set
** of button states, one view). Instead of rewriting all of that, the split
** screen code keeps one "context" per local player and swaps it in while
** that player's input is processed or that player's view is drawn.
*/

#pragma once

#include <stdint.h>
#include <stddef.h>

struct event_t;
struct IntRect;

enum { MAXSPLITPLAYERS = 4 };

// Local players ------------------------------------------------------------

int SplitScreen_NumPlayers();			// local players in the game, at least 1
inline bool SplitScreen_Active() { return SplitScreen_NumPlayers() > 1; }
int SplitScreen_PlayerNum(int local);	// player slot used by a local player
bool SplitScreen_IsLocalPlayer(int pnum);	// is this player slot one of the local players?

// Contexts -----------------------------------------------------------------

int SplitScreen_CurrentContext();
void SplitScreen_SetContext(int local);

// Makes one local player the 'console player' for the lifetime of the object.
struct FSplitContextScope
{
	FSplitContextScope(int local) : Prev(SplitScreen_CurrentContext()) { SplitScreen_SetContext(local); }
	~FSplitContextScope() { SplitScreen_SetContext(Prev); }
private:
	int Prev;
};

// Which local player does an input event belong to?
int SplitScreen_LocalForEvent(const event_t *ev);

// Game flow ----------------------------------------------------------------

void SplitScreen_NewGame(bool playable);	// G_InitNew, before players are set up
void SplitScreen_UpdatePlayers();			// G_Ticker: players joining or leaving mid-game
void SplitScreen_BuildTiccmds(int tic);		// NetUpdate: read the controllers of players 2+
void SplitScreen_RunTiccmds(int tic);		// G_Ticker: hand those commands to the playsim

// While a context other than the first is active, net commands are collected
// for that player instead of being sent as the console player's.
// Returns space for 'bytes' bytes, or null when nothing is being captured.
uint8_t *SplitScreen_CaptureNetBytes(size_t bytes);

// Messages -------------------------------------------------------------------

// The engine prints messages "for the local player". AActor::CheckLocalView
// notes which local player a successful check was about, and whoever prints
// next takes that as the view to print to. -1 means every view.
void SplitScreen_NoteLocalView(int pnum);
int SplitScreen_TakeMessageTarget();
void C_DrawSplitNotify(int local);		// c_notifybuffer.cpp: a view's own message lines

// Status bars (shared_sbar.cpp) ---------------------------------------------

bool ST_SelectSplitStatusBar(int local, bool create);
void SplitScreen_TickStatusBars();		// P_Ticker: the bars of players 2+

// Rendering ----------------------------------------------------------------

bool SplitScreen_ShouldRender();						// draw split views this frame?
void SplitScreen_GetViewRect(int local, int &x, int &y, int &w, int &h);	// in screen pixels, top-left origin
void SplitScreen_SetView(int local, bool scene);		// make one player's view the active view window
void SplitScreen_ClearView();							// back to the normal full-screen view window
bool SplitScreen_GetSceneRect(IntRect &rect);			// for the renderer's scene viewport
bool SplitScreen_GetViewSize(int &w, int &h);			// size of the active split view, false if none
