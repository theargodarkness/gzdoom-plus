/*
** hw_playeroutlines.cpp
** gzdoom-plus: coloured outlines around the other players in co-op, visible
** through walls, so that team mates can always find each other.
**
** The outline is made with the stencil buffer rather than a post-process
** pass, so that it works the same on every backend:
**
**   1. Draw the player's sprite into the stencil buffer only.
**   2. Draw the sprite a few more times in the player's colour, each time
**      shifted a little in a different direction and without depth test.
**      The stencil keeps these copies out of the sprite's own area, so only
**      a rim around it remains.
**   3. Take the sprite out of the stencil buffer again.
*/

#include "doomstat.h"
#include "d_player.h"
#include "g_levellocals.h"
#include "r_utility.h"
#include "r_data/sprites.h"
#include "actorinlines.h"
#include "texturemanager.h"
#include "c_cvars.h"
#include "v_video.h"
#include "flatvertices.h"
#include "hw_renderstate.h"
#include "hw_drawinfo.h"

EXTERN_CVAR(Bool, coop_revive)

CVAR(Bool, r_playeroutlines, true, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
CUSTOM_CVAR(Float, r_playeroutlines_width, 2.f, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self < 1.f) self = 1.f;
	else if (self > 8.f) self = 8.f;
}
CUSTOM_CVAR(Float, r_playeroutlines_alpha, 0.9f, CVAR_ARCHIVE | CVAR_GLOBALCONFIG)
{
	if (self < 0.1f) self = 0.1f;
	else if (self > 1.f) self = 1.f;
}

namespace
{
	struct OutlineQuad
	{
		FGameTexture *texture;
		float x1, y1, x2, y2;	// left and right edge on the map
		float z1, z2;			// top and bottom
		float ul, ur, vt, vb;
		float rightX, rightY;	// the camera's right vector on the map
	};

	void DrawQuad(FRenderState &state, const OutlineQuad &q, float shiftRight, float shiftUp)
	{
		const float sx = q.rightX * shiftRight;
		const float sy = q.rightY * shiftRight;

		auto vert = screen->mVertexData->AllocVertices(4);
		auto vp = vert.first;
		vp[0].Set(q.x1 + sx, q.z1 + shiftUp, q.y1 + sy, q.ul, q.vt);
		vp[1].Set(q.x2 + sx, q.z1 + shiftUp, q.y2 + sy, q.ur, q.vt);
		vp[2].Set(q.x1 + sx, q.z2 + shiftUp, q.y1 + sy, q.ul, q.vb);
		vp[3].Set(q.x2 + sx, q.z2 + shiftUp, q.y2 + sy, q.ur, q.vb);
		state.Draw(DT_TriangleStrip, vert.second, 4);
	}
}

void HWDrawInfo::DrawPlayerOutlines(FRenderState &state)
{
	if (!r_playeroutlines || !multiplayer || deathmatch)
	{
		return;
	}

	auto &vp = Viewpoint;
	if (vp.camera == nullptr || vp.IsOrtho())
	{
		return;
	}

	// The size of one screen pixel at distance 1.
	const float projY = VPUniforms.mProjectionMatrix.get()[5];
	const int viewHeight = screen->mSceneViewport.height;
	if (projY <= 0.f || viewHeight <= 0)
	{
		return;
	}
	const float pixelSize = 2.f / (projY * viewHeight);
	// The width is given for a 1080 pixel high view.
	const float pixels = max(1.f, r_playeroutlines_width * viewHeight / 1080.f);

	bool setup = false;

	for (unsigned i = 0; i < MAXPLAYERS; ++i)
	{
		if (!playeringame[i]) continue;

		AActor *mo = players[i].mo;
		if (mo == nullptr || mo == vp.camera || mo->Level != Level) continue;
		if (mo->renderflags & RF_INVISIBLE) continue;
		// The dead are not outlined, unless they are waiting to be revived.
		if (mo->health <= 0 && !(coop_revive && players[i].playerstate == PST_DEAD)) continue;
		if (mo->sprite <= 0 || (unsigned)mo->sprite >= sprites.Size()) continue;

		const DVector3 pos = mo->InterpolatedPosition(vp.TicFrac);
		const DVector2 diff = pos.XY() - vp.Pos.XY();
		const double depth = diff.X * vp.ViewVector.X + diff.Y * vp.ViewVector.Y;
		if (depth < 16.) continue;	// behind the camera

		bool mirror = false;
		const DAngle sprangle = mo->GetSpriteAngle(diff.Angle(), vp.TicFrac);
		const FTextureID patch = sprites[mo->sprite].GetSpriteFrame(mo->frame, -1, sprangle, &mirror, !!(mo->renderflags & RF_SPRITEFLIP));
		if (!patch.isValid()) continue;
		auto tex = TexMan.GetGameTexture(patch, false);
		if (tex == nullptr || !tex->isValid()) continue;

		const auto &spi = tex->GetSpritePositioning(1);
		OutlineQuad q;
		q.texture = tex;
		q.vt = spi.GetSpriteVT();
		q.vb = spi.GetSpriteVB();

		auto r = spi.GetSpriteRect();
		if (mirror ^ !!(mo->renderflags & RF_XFLIP))
		{
			r.left = -r.width - r.left;	// mirror the sprite's x-offset
			q.ul = spi.GetSpriteUL();
			q.ur = spi.GetSpriteUR();
		}
		else
		{
			q.ul = spi.GetSpriteUR();
			q.ur = spi.GetSpriteUL();
		}
		r.Scale(mo->Scale.X, mo->Scale.Y);

		const float x = (float)pos.X;
		const float y = (float)pos.Y;
		const float z = (float)(pos.Z - mo->Floorclip);
		const float rightfac = -r.left;
		const float leftfac = rightfac - r.width;
		const float viewvecX = (float)vp.ViewVector.X;
		const float viewvecY = (float)vp.ViewVector.Y;

		q.z1 = z - r.top;
		q.z2 = q.z1 - r.height;
		q.x1 = x - viewvecY * leftfac;
		q.x2 = x - viewvecY * rightfac;
		q.y1 = y + viewvecX * leftfac;
		q.y2 = y + viewvecX * rightfac;
		q.rightX = -viewvecY;
		q.rightY = viewvecX;

		if (!setup)
		{
			// Plain, unlit drawing that ignores what is in front of it.
			setup = true;
			state.SetVertexBuffer(screen->mVertexData);
			state.EnableTexture(true);
			state.EnableBrightmap(false);
			state.EnableFog(false);
			state.SetFog(0, 0);
			state.SetNoSoftLightLevel();
			state.SetLightIndex(-1);
			state.SetDynLight(0, 0, 0);
			state.SetObjectColor(0xffffffff);
			state.SetAddColor(0);
			state.SetNormal(0, 0, 0);
			state.ClearDepthBias();
			state.EnableDepthTest(false);
			state.SetRenderStyle(STYLE_Translucent);
			state.SetTextureMode(TM_STENCIL);
			state.AlphaFunc(Alpha_GEqual, 0.5f);
		}

		const uint32_t color = players[i].userinfo.GetColor();
		state.SetColor(RPART(color) / 255.f, GPART(color) / 255.f, BPART(color) / 255.f, r_playeroutlines_alpha);
		state.SetMaterial(tex, UF_Sprite, CTF_Expand, CLAMP_XY, NO_TRANSLATION, -1);

		// 1. Mark the sprite itself.
		state.SetStencil(0, SOP_Increment, SF_ColorMaskOff | SF_DepthMaskOff);
		DrawQuad(state, q, 0, 0);

		// 2. The rim: shifted copies, kept out of the marked area.
		state.SetStencil(0, SOP_Keep, SF_DepthMaskOff);
		const float shift = pixels * pixelSize * (float)depth;
		static const float dirs[8][2] =
		{
			{ 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
			{ 0.7071f, 0.7071f }, { -0.7071f, 0.7071f }, { 0.7071f, -0.7071f }, { -0.7071f, -0.7071f }
		};
		for (auto &dir : dirs)
		{
			DrawQuad(state, q, dir[0] * shift, dir[1] * shift);
		}

		// 3. Unmark the sprite.
		state.SetStencil(1, SOP_Decrement, SF_ColorMaskOff | SF_DepthMaskOff);
		DrawQuad(state, q, 0, 0);
	}

	if (setup)
	{
		state.SetStencil(0, SOP_Keep, SF_AllOn);
		state.EnableDepthTest(true);
		state.SetTextureMode(TM_NORMAL);
		state.AlphaFunc(Alpha_GEqual, 0.f);
		state.ResetColor();
	}
}
