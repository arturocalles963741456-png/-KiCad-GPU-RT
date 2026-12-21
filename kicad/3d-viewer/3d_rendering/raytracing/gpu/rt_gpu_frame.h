/*
 * This program source code file is part of KiCad, a free EDA CAD application.
 *
 * GPU raytracing backend — per-frame parameters (no OpenGL dependency).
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

#ifndef RT_GPU_FRAME_H
#define RT_GPU_FRAME_H

#include <cstdint>
#include <vector>

#include <plugins/3dapi/xv3d_types.h>

struct RT_GPU_LIGHT
{
    int     type = 0;       ///< 0 = directional, 1 = point
    SFVEC3F vec;            ///< direction to the light (directional) or position (point)
    SFVEC3F color;
    bool    castShadows = true;
};

/// Everything the shader needs for one frame (camera, lights and the raytracing settings).
struct RT_GPU_FRAME
{
    int     width = 0;
    int     height = 0;
    SFVEC2F disp = SFVEC2F( 0.0f );   ///< sample displacement (DISP_FACTOR, 0 in ortho)
    SFVEC3F camNC, camHalfRight, camHalfUp, camPos, camDir;
    bool    ortho = false;
    SFVEC3F bgTop, bgBottom;

    std::vector<RT_GPU_LIGHT> lights;

    bool  shadows = true;
    int   shadowSamples = 1;
    float spreadShadows = 0.0f;
    bool  reflections = true;
    bool  refractions = true;
    float spreadReflections = 0.0f;
    float spreadRefractions = 0.0f;
    bool  antiAliasing = false;
    bool  preview = false;         ///< legacy cheap preview (primary hit only)
    bool  interactive = false;     ///< camera moving: 1 sample, 1 ray per effect, reduced size
    int   rayCap = 0;              ///< >0: max reflection/refraction rays per hit
    bool  game = false;            ///< game mode: 1 frame per redraw + temporal accumulation
    bool  moving = false;          ///< camera moving (game mode: short history)
    bool  stochasticShadows = false; ///< one random shadowed light per pixel (game mode, moving)
    SFVEC2F jitter = SFVEC2F( 0.0f ); ///< game mode: sub-pixel offset of this frame
    int   previewScale = 1;        ///< >1: render every Nth pixel and fill the block (moving)
    bool  srgb = true;

    float hitOffset = 0.0f;        ///< GetNonCopperLayerThickness() * 0.6
    float refrOffset = 0.0f;       ///< GetNonCopperLayerThickness() * 0.25
    float bevelThickness = 0.0f;   ///< g_BevelThickness3DU
    float bevelExtentFactor = 0.0f;
    uint32_t seed = 0;
};

#endif // RT_GPU_FRAME_H
