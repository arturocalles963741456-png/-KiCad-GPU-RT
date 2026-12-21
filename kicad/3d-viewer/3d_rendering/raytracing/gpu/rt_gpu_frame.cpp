/*
 * This program source code file is part of KiCad, a free EDA CAD application.
 *
 * GPU raytracing backend — filling RT_GPU_FRAME from the CPU raytracer state.
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the
 * Free Software Foundation, either version 3 of the License, or (at your
 * option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along
 * with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

#include "rt_gpu_frame.h"
#include "rt_gpu_scene.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

#include <advanced_config.h>

#include "../render_3d_raytrace_base.h"

extern float g_BevelThickness3DU;


static float srgbToLinear( float aC )
{
    return aC <= 0.04045f ? aC / 12.92f : std::pow( ( aC + 0.055f ) / 1.055f, 2.4f );
}


void RENDER_3D_RAYTRACE_BASE::fillGpuFrame( RT_GPU_FRAME& f, bool aIsMoving )
{
    const auto&           cfg = m_boardAdapter.m_Cfg->m_Render;
    const CAMERA_FRUSTUM& fr = m_camera.GetFrustum();

    f.width = m_windowSize.x;
    f.height = m_windowSize.y;
    f.ortho = m_camera.GetProjection() == PROJECTION_TYPE::ORTHO;
    f.disp = f.ortho ? SFVEC2F( 0.0f ) : SFVEC2F( 0.075f );   // DISP_FACTOR
    f.camNC = fr.nc;
    f.camHalfRight = m_camera.GetRight() * ( fr.nw * 0.5f );
    f.camHalfUp = m_camera.GetUp() * ( fr.nh * 0.5f );
    f.camPos = m_camera.GetPos();
    f.camDir = m_camera.GetDir();

    auto bg = [&]( const SFVEC4F& aC )
    {
        // ConvertSRGBAToLinear( premultiplyAlpha( c ) ), as RENDER_3D_RAYTRACE_BASE::render()
        return SFVEC3F( srgbToLinear( aC.r * aC.a ), srgbToLinear( aC.g * aC.a ),
                        srgbToLinear( aC.b * aC.a ) );
    };

    f.bgTop = bg( m_boardAdapter.m_BgColorTop );
    f.bgBottom = bg( m_boardAdapter.m_BgColorBot );

    RT_GPU_SCENE::ConvertLights( m_lights, f.lights );

    // While the camera moves ("interactive" frames) everything stays on, like a game: shadows,
    // reflections and refractions with one ray each, rendered at a reduced size and scaled up
    // smoothly (KICAD_RT_GPU_MOVE_SCALE, default 0.67 = the logical size of a 150 % desktop).
    // When the camera stops, the full-quality frame refines progressively.
    float moveScale = 0.67f;

    if( const char* env = std::getenv( "KICAD_RT_GPU_MOVE_SCALE" ) )
        moveScale = std::clamp( (float) std::atof( env ), 0.25f, 1.0f );

    // Game mode (default): every redraw renders ONE frame at full resolution with all the
    // effects (one ray each, one randomly chosen shadowed light per pixel) and the shader
    // accumulates it with the previous frames reprojected to the new camera (like a game's
    // TAA). KICAD_RT_GPU_CLASSIC=1 restores the 5-sample progressive mode.
    const char* classic = std::getenv( "KICAD_RT_GPU_CLASSIC" );
    f.game = !( classic && *classic && std::strcmp( classic, "0" ) != 0 );
    f.moving = aIsMoving;

    if( f.game )
        aIsMoving = false;   // same quality and size while moving: the history does the rest

    f.preview = false;
    f.interactive = aIsMoving;
    f.previewScale = 1;
    f.rayCap = ( aIsMoving || f.game ) ? 1 : 0;

    if( aIsMoving )
    {
        f.width = std::max( 1, (int) std::lround( m_windowSize.x * moveScale ) );
        f.height = std::max( 1, (int) std::lround( m_windowSize.y * moveScale ) );
    }

    f.shadows = cfg.raytrace_shadows;
    f.shadowSamples = aIsMoving ? 1 : cfg.raytrace_nrsamples_shadows;

    if( f.game )
    {
        // moving: one random shadowed light per pixel (fast); still: one jittered ray per light
        // and frame, so the accumulation converges to clean soft shadows quickly
        f.stochasticShadows = false;   // exactas siempre: sin grano al mover (≈ +25 % de coste)
        f.shadowSamples = 1;
    }
    f.spreadShadows = cfg.raytrace_spread_shadows;
    f.reflections = cfg.raytrace_reflections;
    f.refractions = cfg.raytrace_refractions;
    f.spreadReflections = cfg.raytrace_spread_reflections;
    f.spreadRefractions = cfg.raytrace_spread_refractions;
    f.antiAliasing = cfg.raytrace_anti_aliasing;
    f.srgb = true;   // USE_SRGB_SPACE (post-processing not ported yet)

    const float nonCopper = m_boardAdapter.GetNonCopperLayerThickness();
    f.hitOffset = nonCopper * 0.6f;
    f.refrOffset = nonCopper * 0.25f;
    f.bevelThickness = g_BevelThickness3DU;
    f.bevelExtentFactor = ADVANCED_CFG::GetCfg().m_3DRT_BevelExtentFactor;
    f.seed++;
}
