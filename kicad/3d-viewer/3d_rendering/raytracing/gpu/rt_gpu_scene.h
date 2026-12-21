/*
 * This program source code file is part of KiCad, a free EDA CAD application.
 *
 * GPU raytracing backend (compute shader) — scene exporter.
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

#ifndef RT_GPU_SCENE_H
#define RT_GPU_SCENE_H

#include <cstdint>
#include <unordered_map>
#include <vector>

#include <list>
#include <map>
#include <string>

#include <plugins/3dapi/xv3d_types.h>

class ACCELERATOR_3D;
class BVH_PBRT;
class LIGHT;
#include "rt_gpu_frame.h"
class OBJECT_2D;
class OBJECT_3D;
class BBOX_2D;
class MATERIAL;
class MATERIAL_GENERATOR;

/**
 * Flattens the scene that RENDER_3D_RAYTRACE_BASE::Reload() builds (BVH_PBRT + its primitives,
 * 2D shapes, materials and procedural normal generators) into three plain buffers that the
 * compute shader (rt_gpu.comp) reads as SSBOs.  Nothing is re-tessellated: every primitive keeps
 * its analytic description, so the GPU result matches the CPU raytracer.
 *
 * Layouts are documented in gpu/*.glsl (scene3d.glsl, shapes2d.glsl, shading.glsl).
 */
class RT_GPU_SCENE
{
public:
    RT_GPU_SCENE() = default;

    /// @return false if the accelerator is not a BVH_PBRT or has no nodes.
    bool Build( const ACCELERATOR_3D* aAccelerator );

    void Clear();

    /// Convert RENDER_3D_RAYTRACE_BASE::m_lights (POINT_LIGHT / DIRECTIONAL_LIGHT) for the shader.
    static void ConvertLights( const std::list<LIGHT*>& aLights, std::vector<RT_GPU_LIGHT>& aOut );

    const std::vector<uint32_t>& Nodes() const { return m_nodes; }   ///< 8 words per node
    const std::vector<uint32_t>& Prims() const { return m_prims; }   ///< object offsets in Data()
    const std::vector<uint32_t>& Data() const { return m_data; }

    /**
     * Test helper: write nodes.bin, prims.bin, data.bin, frame.json and (if given) the CPU
     * reference image cpu.rgba to aDir.  Used with KICAD_RT_GPU_DUMP and tools/compare_gpu.py.
     */
    bool Dump( const std::string& aDir, const RT_GPU_FRAME& aFrame, const uint8_t* aRgba,
               int aW, int aH, int aOffX, int aOffY ) const;

    int      NodeCount() const { return (int) ( m_nodes.size() / 8 ); }
    uint32_t PerlinOffset() const { return m_perlinOffset; }

    /// Statistics for the log.
    size_t   ObjectCount() const { return m_objMap.size(); }
    size_t   UnsupportedCount() const { return m_unsupported; }
    /// Deepest reflection/refraction recursion of any material (bounce levels the GPU needs).
    int      MaxRecursion() const { return m_maxRecursion; }
    size_t   GridCells() const { return m_gridCells; }
    size_t   GridItems() const { return m_gridItems; }

private:
    uint32_t addObject( const OBJECT_3D* aObj );
    uint32_t addShape2D( const OBJECT_2D* aShape, bool aAllowCsg = true );
    uint32_t addMaterial( const MATERIAL* aMat );
    void     addPerlinTable();
    void     writeCsgGrid( const BBOX_2D& aBox, const std::vector<const OBJECT_2D*>& aB );

    void     putF( float aValue );
    void     putU( uint32_t aValue ) { m_data.push_back( aValue ); }
    void     putF2( float aX, float aY ) { putF( aX ); putF( aY ); }
    void     putF3( float aX, float aY, float aZ ) { putF( aX ); putF( aY ); putF( aZ ); }

    std::vector<uint32_t> m_nodes;
    std::vector<uint32_t> m_prims;
    std::vector<uint32_t> m_data;
    uint32_t              m_perlinOffset = 0;
    size_t                m_unsupported = 0;
    std::map<std::string, int> m_unsupportedTypes;   ///< class name -> count (diagnostics)
    int                   m_maxRecursion = 0;
    size_t                m_gridCells = 0;
    size_t                m_gridItems = 0;
    uint32_t              m_fallbackShape = UINT32_MAX;

    std::unordered_map<const OBJECT_3D*, uint32_t> m_objMap;
    std::unordered_map<const OBJECT_2D*, uint32_t> m_shapeMap;
    std::unordered_map<const MATERIAL*, uint32_t>  m_matMap;
};

#endif // RT_GPU_SCENE_H
