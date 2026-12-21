/*
 * This program source code file is part of KiCad, a free EDA CAD application.
 *
 * Copyright (C) 2015-2020 Mario Luzeiro <mrluzeiro@ua.pt>
 * Copyright (C) 2024 Alex Shvartzkop <dudesuchamazing@gmail.com>
 * Copyright The KiCad Developers, see AUTHORS.txt for contributors.
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, you may find one here:
 * http://www.gnu.org/licenses/old-licenses/gpl-2.0.html
 * or you may search the http://www.gnu.org website for the version 2 license,
 * or you may write to the Free Software Foundation, Inc.,
 * 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA
 */

#include <kicad_gl/kiglad.h> // Must be included first

#include <algorithm>
#include <atomic>
#include <chrono>
#include <thread>
#include <cstdlib>
#include <cstring>

#include <wx/log.h>

#include "render_3d_raytrace_gl.h"
#include "../orphaned_gl_objects.h"
#include "../common_ogl/ogl_utils.h"

#include <core/profile.h>        // To use GetRunningMicroSecs or another profiling utility
#include <eda_3d_canvas.h>
static const wxChar* traceRtGpuGl = wxT( "KI_TRACE_RT_GPU" );


RENDER_3D_RAYTRACE_GL::RENDER_3D_RAYTRACE_GL( EDA_3D_CANVAS* aCanvas, BOARD_ADAPTER& aAdapter,
                                              CAMERA& aCamera ) :
    RENDER_3D_RAYTRACE_BASE( aAdapter, aCamera )
{
    wxLogTrace( m_logTrace, wxT( "RENDER_3D_RAYTRACE_GL::RENDER_3D_RAYTRACE_GL" ) );

    m_openglSupportsVertexBufferObjects = false;
    m_pboId       = GL_NONE;
    m_pboDataSize = 0;
}


RENDER_3D_RAYTRACE_GL::~RENDER_3D_RAYTRACE_GL()
{
    deletePbo();

    if( !ORPHANED_GL_OBJECTS::Active() )
        m_gpu.Release();
}


bool RENDER_3D_RAYTRACE_GL::redrawGpu( bool aIsMoving, bool aInvalidate, bool aCameraChanged,
                                       REPORTER* aStatusReporter, bool& aHandled )
{
    aHandled = false;

    if( m_gpuFailed || !RT_GPU_RENDERER::IsEnabled() )
        return false;

    if( !m_gpu.HasScene() && aStatusReporter )
        aStatusReporter->Report( _( "Compiling GPU raytracer shaders (first time only)..." ) );

    if( !m_gpu.Init() )
    {
        wxLogTrace( traceRtGpuGl, wxT( "GPU raytracer disabled: %s" ),
                    wxString::FromUTF8( m_gpu.GetError() ) );
        m_gpuFailed = true;
        return false;
    }

    if( m_gpuSceneDirty || !m_gpu.HasScene() )
    {
        if( !m_gpuScene.Build( m_accelerator ) )
        {
            wxLogTrace( traceRtGpuGl, wxT( "GPU raytracer: accelerator is not a BVH_PBRT" ) );
            m_gpuFailed = true;
            return false;
        }

        m_gpu.Upload( m_gpuScene );
        m_gpuSceneDirty = false;
        aInvalidate = true;
    }

    if( m_cameraLight )
        m_cameraLight->SetDirection( -m_camera.GetDir() );

    // ---------------------------------------------------------------- game mode (default)
    // One frame per redraw at full resolution; the shader reprojects and accumulates the
    // previous frames, so the image stays complete while the camera moves and keeps refining
    // (up to 64 frames) when it stops.  Only a scene/settings change drops the history.
    {
        RT_GPU_FRAME probe;
        fillGpuFrame( probe, aIsMoving );

        if( probe.game )
        {
            static const int MAX_STILL_FRAMES = 48;

            if( aInvalidate )
            {
                m_gpu.ResetHistory();
                m_gpuStill = 0;
            }

            if( aIsMoving || aCameraChanged )
                m_gpuStill = 0;

            if( m_gpuStill >= MAX_STILL_FRAMES && !aIsMoving )
            {
                // converged: just show the last image again
                m_gpu.Blit( 0, 0, m_windowSize.x, m_windowSize.y );
                aHandled = true;
                m_renderState = RT_RENDER_STATE_FINISH;
                return false;
            }

            // Halton(2,3) sub-pixel jitter: antialiasing comes from the accumulation
            auto halton = []( int aIndex, int aBase )
            {
                float f = 1.0f, r = 0.0f;

                for( int i = aIndex; i > 0; i /= aBase )
                {
                    f /= (float) aBase;
                    r += f * (float) ( i % aBase );
                }

                return r;
            };

            m_gpuFrameIndex++;
            probe.seed = m_gpuFrameIndex;
            // No camera jitter: a sub-pixel shift per frame made the image visibly "vibrate"
            // while refining.  Set KICAD_RT_GPU_JITTER=1 to get antialiasing by accumulation.
            static const bool useJitter = []
            {
                const char* env = std::getenv( "KICAD_RT_GPU_JITTER" );
                return env && *env && std::strcmp( env, "0" ) != 0;
            }();

            probe.jitter = ( aIsMoving || !useJitter )
                                   ? SFVEC2F( 0.25f )   // 0.25 = centre (the shader subtracts it)
                                   : SFVEC2F( halton( m_gpuFrameIndex % 1024 + 1, 2 ),
                                              halton( m_gpuFrameIndex % 1024 + 1, 3 ) );

            if( !m_gpu.RenderSample( probe, 0 ) )
            {
                m_gpuFailed = true;
                return false;
            }

            m_gpuStill = aIsMoving ? 0 : m_gpuStill + 1;
            m_gpu.Blit( 0, 0, m_windowSize.x, m_windowSize.y );

            if( aStatusReporter )
            {
                if( aIsMoving )
                    aStatusReporter->Report( wxString::Format( _( "GPU: %.0f ms/frame" ),
                                                               m_gpu.LastRenderMs() ) );
                else if( m_gpuStill < MAX_STILL_FRAMES )
                    aStatusReporter->Report( wxString::Format( _( "Refining (GPU): %d/%d" ),
                                                               m_gpuStill, MAX_STILL_FRAMES ) );
                else
                    aStatusReporter->Report( wxString::Format( _( "GPU: %.0f ms/frame (done)" ),
                                                               m_gpu.LastRenderMs() ) );
            }

            aHandled = true;
            m_renderState = RT_RENDER_STATE_FINISH;
            return aIsMoving || m_gpuStill < MAX_STILL_FRAMES;
        }
    }

    // ---------------------------------------------------------------- classic mode
    // (KICAD_RT_GPU_CLASSIC=1): 5 progressive samples, cheap interactive frames while moving
    if( aInvalidate || aCameraChanged || aIsMoving || ( m_gpuFrame.interactive && !aIsMoving ) )
        m_gpuSample = m_gpuSamples = 0;

    if( m_gpuSamples == 0 )
    {
        uint32_t seed = m_gpuFrame.seed;
        fillGpuFrame( m_gpuFrame, aIsMoving );
        m_gpuFrame.seed = seed + 1;
        m_gpuSamples = RT_GPU_RENDERER::SampleCount( m_gpuFrame );
        m_gpuMs = 0.0;
    }

    if( m_gpuSample < m_gpuSamples )
    {
        // One antialiasing sample per call: the image refines progressively and the UI keeps
        // responding between samples (like the CPU path does between blocks)
        if( !m_gpu.RenderSample( m_gpuFrame, m_gpuSample ) )
        {
            m_gpuFailed = true;
            return false;
        }

        m_gpuSample++;
        m_gpuMs += m_gpu.LastRenderMs();

        if( aStatusReporter && !aIsMoving )
        {
            if( m_gpuSample < m_gpuSamples )
                aStatusReporter->Report( wxString::Format( _( "Rendering (GPU): %d/%d" ),
                                                           m_gpuSample, m_gpuSamples ) );
            else
                aStatusReporter->Report( wxString::Format( _( "Rendering time %.0f ms (GPU)" ),
                                                           m_gpuMs ) );
        }
    }

    // No glClear: the blit covers the whole window (clearing first caused a black flash)
    m_gpu.Blit( 0, 0, m_windowSize.x, m_windowSize.y );

    aHandled = true;
    m_renderState = RT_RENDER_STATE_FINISH;

    // More samples to go, or an interactive frame that must be followed by a full-quality one
    return aIsMoving || m_gpuSample < m_gpuSamples;
}


void RENDER_3D_RAYTRACE_GL::deletePbo()
{
    // Delete PBO if it was created
    if( m_openglSupportsVertexBufferObjects )
    {
        if( !ORPHANED_GL_OBJECTS::Active() && glIsBuffer( m_pboId ) )
            glDeleteBuffers( 1, &m_pboId );

        m_pboId = GL_NONE;
    }
}


void RENDER_3D_RAYTRACE_GL::SetCurWindowSize( const wxSize& aSize )
{
    if( m_windowSize != aSize )
    {
        m_windowSize = aSize;
        glViewport( 0, 0, m_windowSize.x, m_windowSize.y );

        initPbo();
    }
}


bool RENDER_3D_RAYTRACE_GL::Redraw( bool aIsMoving, REPORTER* aStatusReporter,
                                    REPORTER* aWarningReporter )
{
    bool requestRedraw = false;

    // Initialize openGL if need
    if( !m_canvasInitialized )
    {
        m_canvasInitialized = true;

        //aIsMoving = true;
        requestRedraw = true;

        // It will assign the first time the windows size, so it will now
        // revert to preview mode the first time the Redraw is called
        m_oldWindowsSize = m_windowSize;
        initializeBlockPositions();
    }

    // The GPU path redraws continuously (temporal refinement): only show the busy cursor while
    // the board is being (re)loaded, otherwise the mouse would flicker to "busy" all the time
    std::unique_ptr<BUSY_INDICATOR> busy;

    if( m_reloadRequested || !RT_GPU_RENDERER::IsEnabled() || m_gpuFailed )
        busy = CreateBusyIndicator();

    // Reload board if it was requested
    if( m_reloadRequested )
    {
        if( aStatusReporter )
            aStatusReporter->Report( _( "Loading..." ) );

        //aIsMoving = true;
        requestRedraw = true;
        Reload( aStatusReporter, aWarningReporter, false );
        m_gpuSceneDirty = true;
    }


    // Recalculate constants if windows size was changed
    if( m_windowSize != m_oldWindowsSize )
    {
        m_oldWindowsSize = m_windowSize;
        aIsMoving = true;
        requestRedraw = true;

        initializeBlockPositions();
    }

    // Clear buffers
    glClearColor( 0.0f, 0.0f, 0.0f, 0.0f );
    glClearDepth( 1.0f );
    glClearStencil( 0x00 );
    glClear( GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT );

    // 4-byte pixel alignment
    glPixelStorei( GL_UNPACK_ALIGNMENT, 4 );

    glDisable( GL_STENCIL_TEST );
    glDisable( GL_LIGHTING );
    glDisable( GL_COLOR_MATERIAL );
    glDisable( GL_DEPTH_TEST );
    glDisable( GL_TEXTURE_2D );
    glDisable( GL_BLEND );
    glDisable( GL_MULTISAMPLE );

    const bool was_camera_changed = m_camera.ParametersChanged();

    // GPU raytracer (compute shader).  Falls through to the CPU path when it is disabled or
    // not available on this OpenGL context.
    {
        bool handled = false;
        bool again = redrawGpu( aIsMoving, requestRedraw, was_camera_changed, aStatusReporter,
                                handled );

        if( handled )
            return requestRedraw || again;
    }

    if( requestRedraw || aIsMoving || was_camera_changed )
        m_renderState = RT_RENDER_STATE_MAX; // Set to an invalid state,
                                             // so it will restart again latter

    // This will only render if need, otherwise it will redraw the PBO on the screen again
    if( aIsMoving || was_camera_changed )
    {
        // Set head light (camera view light) with the opposite direction of the camera
        if( m_cameraLight )
            m_cameraLight->SetDirection( -m_camera.GetDir() );

        OglDrawBackground( premultiplyAlpha( m_boardAdapter.m_BgColorTop ),
                           premultiplyAlpha( m_boardAdapter.m_BgColorBot ) );

        // Bind PBO
        glBindBuffer( GL_PIXEL_UNPACK_BUFFER, m_pboId );

        // Get the PBO pixel pointer to write the data
        uint8_t* ptrPBO = (uint8_t *)glMapBuffer( GL_PIXEL_UNPACK_BUFFER, GL_WRITE_ONLY );

        if( ptrPBO )
        {
            renderPreview( ptrPBO );

            // release pointer to mapping buffer, this initialize the coping to PBO
            glUnmapBuffer( GL_PIXEL_UNPACK_BUFFER );
        }

        glWindowPos2i( m_xoffset, m_yoffset );
    }
    else
    {
        // Bind PBO
        glBindBuffer( GL_PIXEL_UNPACK_BUFFER, m_pboId );

        if( m_renderState != RT_RENDER_STATE_FINISH )
        {
            // Get the PBO pixel pointer to write the data
            uint8_t* ptrPBO = (uint8_t *)glMapBuffer( GL_PIXEL_UNPACK_BUFFER, GL_WRITE_ONLY );

            if( ptrPBO )
            {
                render( ptrPBO, aStatusReporter );

                if( m_renderState != RT_RENDER_STATE_FINISH )
                    requestRedraw = true;

                // release pointer to mapping buffer, this initialize the coping to PBO
                glUnmapBuffer( GL_PIXEL_UNPACK_BUFFER );
            }
        }

        if( m_renderState == RT_RENDER_STATE_FINISH )
        {
            glClear( GL_COLOR_BUFFER_BIT );
        }

        glWindowPos2i( m_xoffset, m_yoffset );
    }

    // This way it will blend the progress rendering with the last buffer. eg:
    // if it was called after a openGL.
    glEnable( GL_BLEND );
    glBlendFunc( GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA );
    glEnable( GL_ALPHA_TEST );
    glDrawPixels( m_realBufferSize.x, m_realBufferSize.y, GL_RGBA, GL_UNSIGNED_BYTE, 0 );
    glBindBuffer( GL_PIXEL_UNPACK_BUFFER, 0 );

    return requestRedraw;
}


void RENDER_3D_RAYTRACE_GL::initPbo()
{
    if( GLAD_GL_VERSION_1_5 )
    {
        m_openglSupportsVertexBufferObjects = true;

        // Try to delete vbo if it was already initialized
        deletePbo();

        // Learn about Pixel buffer objects at:
        // http://www.songho.ca/opengl/gl_pbo.html
        // http://web.eecs.umich.edu/~sugih/courses/eecs487/lectures/25-PBO+Mipmapping.pdf
        // "create 2 pixel buffer objects, you need to delete them when program exits.
        // glBufferData with NULL pointer reserves only memory space."

        // This sets the number of RGBA pixels
        m_pboDataSize =  m_realBufferSize.x * m_realBufferSize.y * 4;

        glGenBuffers( 1, &m_pboId );
        glBindBuffer( GL_PIXEL_UNPACK_BUFFER, m_pboId );
        glBufferData( GL_PIXEL_UNPACK_BUFFER, m_pboDataSize, 0, GL_STREAM_DRAW );
        glBindBuffer( GL_PIXEL_UNPACK_BUFFER, 0 );

        wxLogTrace( m_logTrace,
                    wxT( "RENDER_3D_RAYTRACE_GL:: GL Version 1.5+ is supported" ) );
    }
}
