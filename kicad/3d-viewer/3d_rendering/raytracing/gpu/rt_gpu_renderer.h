/*
 * This program source code file is part of KiCad, a free EDA CAD application.
 *
 * GPU raytracing backend (compute shaders) — OpenGL 4.3 dispatcher.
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

#ifndef RT_GPU_RENDERER_H
#define RT_GPU_RENDERER_H

#include <kicad_gl/kiglad.h>

#include <cstdint>
#include <string>
#include <vector>

#include "rt_gpu_frame.h"

class RT_GPU_SCENE;

/**
 * Runs the raytracer as a chain of small compute kernels (gpu/shaders/kernels.glsl):
 *
 *   per tile: gen → per bounce level [trace, local, spawn] → final
 *
 * One call to RenderSample() computes one antialiasing sample of the whole frame and adds it
 * to the accumulation texture, so the caller can show the image progressively and keep the UI
 * responsive.  A single big kernel was ~5x slower on NVIDIA (register pressure).
 *
 * Requires a current OpenGL >= 4.3 context; the caller makes it current.
 */
class RT_GPU_RENDERER
{
public:
    RT_GPU_RENDERER() = default;
    ~RT_GPU_RENDERER();

    /// True if the current context exposes OpenGL 4.3 (compute shaders + SSBOs).
    static bool IsSupported();

    /// True if the user asked for it (KICAD_RT_GPU=1 for now) and the context supports it.
    static bool IsEnabled();

    /// Compile the kernels.  Safe to call more than once.
    bool Init();

    /// Upload the flattened scene.  Call after every RENDER_3D_RAYTRACE_BASE::Reload().
    void Upload( const RT_GPU_SCENE& aScene );

    /// Number of antialiasing samples a full-quality frame needs (5 with AA, 1 otherwise).
    static int SampleCount( const RT_GPU_FRAME& aFrame );

    /// Render antialiasing sample aSample (0 clears the accumulation) for the whole frame.
    bool RenderSample( const RT_GPU_FRAME& aFrame, int aSample );

    /// Forget the temporal history (scene or settings changed).  Game mode only.
    void ResetHistory() { m_historyValid = false; }

    /// Copy the last result to the currently bound draw framebuffer at (aX, aY), scaled to
    /// aW x aH (0 = native size; a smaller interactive frame is scaled up with linear filtering).
    void Blit( int aX, int aY, int aW = 0, int aH = 0 );

    /// Read the last result as RGBA8, bottom row first (same as the CPU PBO).
    bool ReadPixels( std::vector<uint8_t>& aOut );

    void Release();

    const std::string& GetError() const { return m_error; }
    bool   HasScene() const { return m_nodeCount > 0; }
    double LastRenderMs() const { return m_lastMs; }

private:
    enum KERNEL { K_GEN = 0, K_TRACE, K_LOCAL, K_SPAWN, K_FINAL, K_COUNT };

    bool  compileKernel( int aKernel );
    void  ensureTargets( int aW, int aH );
    void  ensureStateBuffers();
    void  setUniforms( GLuint aProgram, const RT_GPU_FRAME& aFrame );
    void  dispatch( int aKernel, int aX, int aY, int aW, int aH, int aSample, int aCur );

    GLuint m_programs[K_COUNT] = {};
    GLuint m_ssbo[3] = { 0, 0, 0 };   ///< nodes, prims, data
    GLuint m_rays[2] = { 0, 0 };      ///< ray slots, ping-pong between bounce levels
    GLuint m_counts[2] = { 0, 0 };    ///< rays per pixel
    GLuint m_hits = 0;
    GLuint m_texAccum = 0;
    GLuint m_texColor = 0;
    GLuint m_texNormal = 0;
    GLuint m_texPos = 0;
    GLuint m_texHistColor[2] = { 0, 0 };   ///< game mode: accumulated colour (a = samples)
    GLuint m_texHistPos[2] = { 0, 0 };     ///< game mode: first-hit position of the history
    int    m_histCur = 0;
    bool   m_historyValid = false;
    SFVEC3F m_prevNC, m_prevHR, m_prevHU, m_prevPos, m_prevDir;
    bool   m_prevOrtho = false;
    GLuint m_fbo = 0;
    int    m_texW = 0;
    int    m_texH = 0;
    int    m_nodeCount = 0;
    int    m_maxRecursion = 1;
    uint32_t m_perlinOffset = 0;
    double m_lastMs = 0.0;
    bool   m_initFailed = false;
    std::string m_error;

    static constexpr int TILE = 512;   ///< pixels per side of a tile (state buffers are per tile)
    static constexpr int SLOTS = 4;    ///< secondary rays kept per pixel and bounce level
};

#endif // RT_GPU_RENDERER_H
