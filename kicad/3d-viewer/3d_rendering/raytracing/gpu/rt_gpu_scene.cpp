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

#include "rt_gpu_frame.h"
#include "rt_gpu_scene.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <typeinfo>

#include "../light.h"

#include "../accelerators/bvh_pbrt.h"
#include "../material.h"
#include "../PerlinNoise.h"
#include "../shapes2D/4pt_polygon_2d.h"
#include "../shapes2D/filled_circle_2d.h"
#include "../shapes2D/layer_item_2d.h"
#include "../shapes2D/polygon_2d.h"
#include "../shapes2D/ring_2d.h"
#include "../shapes2D/round_segment_2d.h"
#include "../shapes2D/triangle_2d.h"
#include "../shapes3D/cylinder_3d.h"
#include "../shapes3D/dummy_block_3d.h"
#include "../shapes3D/frustum_3d.h"
#include "../shapes3D/layer_item_3d.h"
#include "../shapes3D/plane_3d.h"
#include "../shapes3D/round_segment_3d.h"
#include "../shapes3D/triangle_3d.h"

// Must match gpu/*.glsl
namespace
{
enum : uint32_t
{
    S2_CIRCLE = 0, S2_CSG = 1, S2_POLYGON = 2, S2_DUMMY = 3, S2_POLY4PT = 4,
    S2_RING = 5, S2_ROUNDSEG = 6, S2_TRIANGLE = 7
};

enum : uint32_t
{
    T3_TRIANGLE = 0, T3_LAYER = 1, T3_CYLINDER = 2, T3_CONE = 3, T3_ROUNDSEG = 4,
    T3_PLANE = 5, T3_DUMMY = 6
};

enum : uint32_t
{
    G_NONE = 0, G_BOARD = 1, G_COPPER = 2, G_SOLDERMASK = 3, G_PLATED = 4,
    G_PLASTIC = 5, G_PLASTIC_SHINE = 6, G_BRUSHED = 7, G_SILK = 8
};

uint32_t floatBits( float aValue )
{
    uint32_t u;
    std::memcpy( &u, &aValue, sizeof( u ) );
    return u;
}
} // namespace


void RT_GPU_SCENE::putF( float aValue )
{
    m_data.push_back( floatBits( aValue ) );
}


void RT_GPU_SCENE::Clear()
{
    m_nodes.clear();
    m_prims.clear();
    m_data.clear();
    m_objMap.clear();
    m_shapeMap.clear();
    m_matMap.clear();
    m_perlinOffset = 0;
    m_unsupported = 0;
    m_unsupportedTypes.clear();
    m_gridCells = 0;
    m_gridItems = 0;
    m_maxRecursion = 0;
    m_fallbackShape = UINT32_MAX;
}


void RT_GPU_SCENE::ConvertLights( const std::list<LIGHT*>& aLights,
                                  std::vector<RT_GPU_LIGHT>& aOut )
{
    aOut.clear();

    for( const LIGHT* light : aLights )
    {
        RT_GPU_LIGHT l;
        l.castShadows = light->GetCastShadows();

        if( auto d = dynamic_cast<const DIRECTIONAL_LIGHT*>( light ) )
        {
            l.type = 0;
            l.vec = d->m_inv_direction;
            l.color = d->m_color;
        }
        else if( auto p = dynamic_cast<const POINT_LIGHT*>( light ) )
        {
            l.type = 1;
            l.vec = p->m_position;
            l.color = p->m_color;
        }
        else
        {
            continue;
        }

        aOut.push_back( l );
    }
}


bool RT_GPU_SCENE::Build( const ACCELERATOR_3D* aAccelerator )
{
    Clear();

    const BVH_PBRT* bvh = dynamic_cast<const BVH_PBRT*>( aAccelerator );

    if( !bvh || !bvh->m_nodes )
        return false;

    // BVH_PBRT does not keep the node count: walk the flattened tree to find it.
    int maxNode = 0;
    {
        std::vector<int> todo = { 0 };

        while( !todo.empty() )
        {
            int n = todo.back();
            todo.pop_back();
            maxNode = std::max( maxNode, n );
            const LinearBVHNode& node = bvh->m_nodes[n];

            if( node.nPrimitives == 0 )
            {
                todo.push_back( n + 1 );
                todo.push_back( node.secondChildOffset );
            }
        }
    }

    const int nodeCount = maxNode + 1;
    m_nodes.reserve( nodeCount * 8 );

    for( int i = 0; i < nodeCount; ++i )
    {
        const LinearBVHNode& node = bvh->m_nodes[i];
        const SFVEC3F&       mn = node.bounds.Min();
        const SFVEC3F&       mx = node.bounds.Max();
        m_nodes.push_back( floatBits( mn.x ) );
        m_nodes.push_back( floatBits( mn.y ) );
        m_nodes.push_back( floatBits( mn.z ) );
        m_nodes.push_back( (uint32_t) node.primitivesOffset ); // == secondChildOffset (union)
        m_nodes.push_back( floatBits( mx.x ) );
        m_nodes.push_back( floatBits( mx.y ) );
        m_nodes.push_back( floatBits( mx.z ) );
        m_nodes.push_back( (uint32_t) node.nPrimitives | ( (uint32_t) node.axis << 16 ) );
    }

    addPerlinTable();

    m_prims.reserve( bvh->m_primitives.size() );

    for( const OBJECT_3D* obj : bvh->m_primitives )
        m_prims.push_back( addObject( obj ) );

    return true;
}


void RT_GPU_SCENE::addPerlinTable()
{
    // material.cpp uses a static PerlinNoise(0).  Building another one with the same seed in the
    // same binary gives exactly the same permutation table (std::default_random_engine is
    // implementation-defined, so it must come from this process, not from a hard-coded table).
    PerlinNoise noise( 0 );
    m_perlinOffset = (uint32_t) m_data.size();

    for( int v : noise.p )
        putU( (uint32_t) v );
}


uint32_t RT_GPU_SCENE::addMaterial( const MATERIAL* aMat )
{
    auto it = m_matMap.find( aMat );

    if( it != m_matMap.end() )
        return it->second;

    const uint32_t off = (uint32_t) m_data.size();
    m_matMap[aMat] = off;

    putF3( aMat->m_ambientColor.r, aMat->m_ambientColor.g, aMat->m_ambientColor.b );
    putF3( aMat->m_emissiveColor.r, aMat->m_emissiveColor.g, aMat->m_emissiveColor.b );
    putF3( aMat->m_specularColor.r, aMat->m_specularColor.g, aMat->m_specularColor.b );
    putF( aMat->m_reflectivity );
    putF( aMat->m_transparency );
    putF( aMat->m_reflection );
    putF( aMat->m_absorbance );
    putU( aMat->m_reflectionRayCount );
    putU( aMat->m_refractionRayCount );
    putU( aMat->m_reflectionRecursionCount );
    putU( aMat->m_refractionRecursionCount );
    putU( aMat->m_castShadows ? 1 : 0 );

    m_maxRecursion = std::max( { m_maxRecursion, (int) aMat->m_reflectionRecursionCount,
                                 (int) aMat->m_refractionRecursionCount } );

    uint32_t type = G_NONE;
    float    s1 = 1.0f;
    float    s2 = 1.0f;
    const MATERIAL_GENERATOR* gen = aMat->m_generator;

    if( auto g = dynamic_cast<const BOARD_NORMAL*>( gen ) )
    {
        type = G_BOARD;
        s1 = g->m_scale;
    }
    else if( auto g = dynamic_cast<const COPPER_NORMAL*>( gen ) )
    {
        // COPPER_NORMAL::Generate returns 0 without a board generator
        if( auto b = dynamic_cast<const BOARD_NORMAL*>( g->m_board_normal_generator ) )
        {
            type = G_COPPER;
            s1 = g->m_scale;
            s2 = b->m_scale;
        }
    }
    else if( auto g = dynamic_cast<const SOLDER_MASK_NORMAL*>( gen ) )
    {
        if( auto c = dynamic_cast<const COPPER_NORMAL*>( g->m_copper_normal_generator ) )
        {
            if( auto b = dynamic_cast<const BOARD_NORMAL*>( c->m_board_normal_generator ) )
            {
                type = G_SOLDERMASK;
                s1 = c->m_scale;
                s2 = b->m_scale;
            }
        }
    }
    else if( auto g = dynamic_cast<const PLATED_COPPER_NORMAL*>( gen ) )
    {
        type = G_PLATED;
        s1 = g->m_scale;
    }
    else if( auto g = dynamic_cast<const PLASTIC_NORMAL*>( gen ) )
    {
        type = G_PLASTIC;
        s1 = g->m_scale;
    }
    else if( auto g = dynamic_cast<const PLASTIC_SHINE_NORMAL*>( gen ) )
    {
        type = G_PLASTIC_SHINE;
        s1 = g->m_scale;
    }
    else if( auto g = dynamic_cast<const BRUSHED_METAL_NORMAL*>( gen ) )
    {
        type = G_BRUSHED;
        s1 = g->m_scale;
    }
    else if( auto g = dynamic_cast<const SILK_SCREEN_NORMAL*>( gen ) )
    {
        type = G_SILK;
        s1 = g->m_scale;
    }

    putU( type );
    putF( s1 );
    putF( s2 );

    return off;
}


uint32_t RT_GPU_SCENE::addShape2D( const OBJECT_2D* aShape, bool aAllowCsg )
{
    auto it = m_shapeMap.find( aShape );

    if( it != m_shapeMap.end() )
        return it->second;

    const OBJECT_2D_TYPE type = aShape->GetObjectType();

    // Children of a CSG item must be written before the CSG record (they are referenced by
    // offset), so handle CSG first.
    if( type == OBJECT_2D_TYPE::CSG )
    {
        const LAYER_ITEM_2D* csg = static_cast<const LAYER_ITEM_2D*>( aShape );

        if( !aAllowCsg )   // only reachable through a nested B item (handled below)
        {
            ++m_unsupported;
            m_unsupportedTypes["2D:nested CSG"]++;
            return addShape2D( csg->m_objectA, false );
        }

        // KiCad nests CSG items: (A - B1) - B2.  Inside() of the nested item is
        // "in A and not in any B1", so the whole thing flattens to A - (B1 + B2), which is the
        // same shape (and the same boundary for Intersect()).  Without this the holes of the
        // inner item were lost (drill holes rendered filled).
        auto appendB = [&]( const LAYER_ITEM_2D* aCsg, std::vector<const OBJECT_2D*>& aList )
        {
            if( aCsg->m_objectB != CSGITEM_EMPTY && aCsg->m_objectB != (void*) CSGITEM_FULL )
            {
                for( const OBJECT_2D* b : *aCsg->m_objectB )
                    aList.push_back( b );
            }
        };

        std::vector<const OBJECT_2D*> listB;
        appendB( csg, listB );

        const OBJECT_2D* objA = csg->m_objectA;

        while( objA && objA->GetObjectType() == OBJECT_2D_TYPE::CSG )
        {
            const LAYER_ITEM_2D* inner = static_cast<const LAYER_ITEM_2D*>( objA );
            appendB( inner, listB );
            objA = inner->m_objectA;
        }

        const uint32_t offA = addShape2D( objA, false );
        std::vector<uint32_t> offB;
        std::vector<const OBJECT_2D*> objB;

        for( const OBJECT_2D* b : listB )
        {
            // A subtracted CSG (C - D) cannot be expressed as a list of holes: approximate it
            // with C (slightly larger hole) and count it for the diagnostics
            while( b && b->GetObjectType() == OBJECT_2D_TYPE::CSG )
            {
                m_unsupportedTypes["2D:CSG inside a B list (approximated)"]++;
                b = static_cast<const LAYER_ITEM_2D*>( b )->m_objectA;
            }

            if( !b )
                continue;

            offB.push_back( addShape2D( b, false ) );
            objB.push_back( b );
        }

        const uint32_t off = (uint32_t) m_data.size();
        m_shapeMap[aShape] = off;
        putU( S2_CSG );
        putU( offA );
        putU( (uint32_t) offB.size() );

        for( uint32_t b : offB )
            putU( b );

        writeCsgGrid( aShape->GetBBox(), objB );
        return off;
    }

    const uint32_t off = (uint32_t) m_data.size();

    switch( type )
    {
    case OBJECT_2D_TYPE::FILLED_CIRCLE:
    {
        auto c = static_cast<const FILLED_CIRCLE_2D*>( aShape );
        putU( S2_CIRCLE );
        putF2( c->m_center.x, c->m_center.y );
        putF( c->m_radius );
        putF( c->m_radius_squared );
        break;
    }

    case OBJECT_2D_TYPE::POLYGON:
    {
        auto p = static_cast<const POLYGON_2D*>( aShape );
        putU( S2_POLYGON );
        putU( (uint32_t) p->m_open_segments.size() );
        putU( (uint32_t) p->m_outers_and_holes.m_Outers.size() );
        putU( (uint32_t) p->m_outers_and_holes.m_Holes.size() );

        for( const SEGMENT_WITH_NORMALS& s : p->m_open_segments )
        {
            putF2( s.m_Start.x, s.m_Start.y );
            putF2( s.m_Precalc_slope.x, s.m_Precalc_slope.y );
            putF2( s.m_Normals.m_Start.x, s.m_Normals.m_Start.y );
            putF2( s.m_Normals.m_End.x, s.m_Normals.m_End.y );
        }

        auto putContours = [&]( const std::vector<SEGMENTS>& aList )
        {
            for( const SEGMENTS& c : aList )
            {
                putU( (uint32_t) c.size() );

                for( const POLYSEGMENT& s : c )
                {
                    putF2( s.m_Start.x, s.m_Start.y );
                    putF( s.m_inv_JY_minus_IY );
                    putF( s.m_JX_minus_IX );
                }
            }
        };

        putContours( p->m_outers_and_holes.m_Outers );
        putContours( p->m_outers_and_holes.m_Holes );
        break;
    }

    case OBJECT_2D_TYPE::DUMMYBLOCK:
    {
        const BBOX_2D& bb = aShape->GetBBox();
        putU( S2_DUMMY );
        putF2( bb.Min().x, bb.Min().y );
        putF2( bb.Max().x, bb.Max().y );
        break;
    }

    case OBJECT_2D_TYPE::POLYGON4PT:
    {
        auto p = static_cast<const POLYGON_4PT_2D*>( aShape );
        putU( S2_POLY4PT );

        for( int i = 0; i < 4; ++i )
            putF2( p->m_segments[i].x, p->m_segments[i].y );

        for( int i = 0; i < 4; ++i )
            putF2( p->m_precalc_slope[i].x, p->m_precalc_slope[i].y );

        for( int i = 0; i < 4; ++i )
            putF2( p->m_seg_normal[i].x, p->m_seg_normal[i].y );

        break;
    }

    case OBJECT_2D_TYPE::RING:
    {
        auto r = static_cast<const RING_2D*>( aShape );
        putU( S2_RING );
        putF2( r->m_center.x, r->m_center.y );
        putF( r->m_inner_radius );
        putF( r->m_outer_radius );
        putF( r->m_inner_radius_squared );
        putF( r->m_outer_radius_squared );
        break;
    }

    case OBJECT_2D_TYPE::ROUNDSEG:
    {
        auto r = static_cast<const ROUND_SEGMENT_2D*>( aShape );
        putU( S2_ROUNDSEG );
        putF2( r->m_segment.m_Start.x, r->m_segment.m_Start.y );
        putF2( r->m_segment.m_End.x, r->m_segment.m_End.y );
        putF2( r->m_leftStart.x, r->m_leftStart.y );
        putF2( r->m_leftEndMinusStart.x, r->m_leftEndMinusStart.y );
        putF2( r->m_leftDir.x, r->m_leftDir.y );
        putF2( r->m_rightStart.x, r->m_rightStart.y );
        putF2( r->m_rightEndMinusStart.x, r->m_rightEndMinusStart.y );
        putF2( r->m_rightDir.x, r->m_rightDir.y );
        putF( r->m_radius );
        putF( r->m_radius_squared );
        break;
    }

    case OBJECT_2D_TYPE::TRIANGLE:
    {
        auto t = static_cast<const TRIANGLE_2D*>( aShape );
        putU( S2_TRIANGLE );
        putF2( t->p3.x, t->p3.y );
        putF( t->m_inv_denominator );
        putF( t->m_p2y_minus_p3y );
        putF( t->m_p3x_minus_p2x );
        putF( t->m_p3y_minus_p1y );
        putF( t->m_p1x_minus_p3x );
        break;
    }

    default:
        // CONTAINER / BVHCONTAINER never end up inside a LAYER_ITEM.  Use an empty dummy so the
        // object simply does not render instead of reading garbage.
        ++m_unsupported;
        m_unsupportedTypes[std::string( "2D:" ) + typeid( *aShape ).name() + "/t"
                           + std::to_string( (int) type )]++;
        putU( S2_DUMMY );
        putF2( 1.0f, 1.0f );
        putF2( -1.0f, -1.0f );
        break;
    }

    m_shapeMap[aShape] = off;
    return off;
}


uint32_t RT_GPU_SCENE::addObject( const OBJECT_3D* aObj )
{
    auto it = m_objMap.find( aObj );

    if( it != m_objMap.end() )
        return it->second;

    // Material and 2D shapes are written first because the object record references them.
    const uint32_t matOff = addMaterial( aObj->GetMaterial() );
    uint32_t       shapeOff = 0;

    const LAYER_ITEM* layer = dynamic_cast<const LAYER_ITEM*>( aObj );

    if( layer )
        shapeOff = addShape2D( layer->m_object2d );

    const uint32_t off = (uint32_t) m_data.size();
    m_objMap[aObj] = off;

    auto header = [&]( uint32_t aType, const SFVEC3F& aDiffuse )
    {
        const BBOX_3D& bb = aObj->GetBBox();
        putU( aType );
        putU( matOff );
        putF3( aDiffuse.r, aDiffuse.g, aDiffuse.b );
        putF3( bb.Min().x, bb.Min().y, bb.Min().z );
        putF3( bb.Max().x, bb.Max().y, bb.Max().z );
        putF( aObj->GetModelTransparency() );
    };

    if( auto t = dynamic_cast<const TRIANGLE*>( aObj ) )
    {
        header( T3_TRIANGLE, SFVEC3F( 1.0f ) );
        putF3( t->m_vertex[0].x, t->m_vertex[0].y, t->m_vertex[0].z );
        putF3( t->m_nu, t->m_nv, t->m_nd );
        putU( t->m_k );
        putF2( t->m_bnu, t->m_bnv );
        putF2( t->m_cnu, t->m_cnv );
        putF3( t->m_n.x, t->m_n.y, t->m_n.z );

        for( int i = 0; i < 3; ++i )
            putF3( t->m_normal[i].x, t->m_normal[i].y, t->m_normal[i].z );

        for( int i = 0; i < 3; ++i )
            putU( t->m_vertexColorRGBA[i] );
    }
    else if( layer )
    {
        header( T3_LAYER, layer->m_diffusecolor );
        putU( shapeOff );
    }
    else if( auto c = dynamic_cast<const TRUNCATED_CONE*>( aObj ) )   // before CYLINDER
    {
        header( T3_CONE, c->m_diffusecolor );
        putF2( c->m_center.x, c->m_center.y );
        putF( c->m_radiusMin );
        putF( c->m_slope );
        putF( c->m_zMin );
        putF( c->m_zMax );
    }
    else if( auto c = dynamic_cast<const CYLINDER*>( aObj ) )
    {
        header( T3_CYLINDER, c->m_diffusecolor );
        putF2( c->m_center.x, c->m_center.y );
        putF( c->m_radius_squared );
        putF( c->m_inv_radius );
    }
    else if( auto r = dynamic_cast<const ROUND_SEGMENT*>( aObj ) )
    {
        header( T3_ROUNDSEG, r->m_diffusecolor );
        putF2( r->m_segment.m_Start.x, r->m_segment.m_Start.y );
        putF2( r->m_segment.m_End.x, r->m_segment.m_End.y );
        putF3( r->m_center_left.x, r->m_center_left.y, r->m_center_left.z );
        putF3( r->m_center_right.x, r->m_center_right.y, r->m_center_right.z );
        putF3( r->m_plane_dir_left.x, r->m_plane_dir_left.y, r->m_plane_dir_left.z );
        putF3( r->m_plane_dir_right.x, r->m_plane_dir_right.y, r->m_plane_dir_right.z );
        putF( r->m_radius );
        putF( r->m_radius_squared );
        putF( r->m_inv_radius );
        putF( r->m_seglen_over_two_squared );
    }
    else if( auto p = dynamic_cast<const XY_PLANE*>( aObj ) )
    {
        header( T3_PLANE, p->m_diffusecolor );
        putF3( p->m_centerPoint.x, p->m_centerPoint.y, p->m_centerPoint.z );
        putF( p->m_xsize );
        putF( p->m_ysize );
    }
    else if( auto d = dynamic_cast<const DUMMY_BLOCK*>( aObj ) )
    {
        header( T3_DUMMY, d->m_diffusecolor );
    }
    else
    {
        // Unknown primitive: an inverted bbox makes every slab test fail.
        ++m_unsupported;
        m_unsupportedTypes[std::string( "3D:" ) + typeid( *aObj ).name()]++;
        putU( T3_DUMMY );
        putU( matOff );
        putF3( 0, 0, 0 );
        putF3( 1, 1, 1 );
        putF3( -1, -1, -1 );
        putF( 0 );
    }

    return off;
}


bool RT_GPU_SCENE::Dump( const std::string& aDir, const RT_GPU_FRAME& f, const uint8_t* aRgba,
                         int aW, int aH, int aOffX, int aOffY ) const
{
    auto writeBin = [&]( const char* aName, const void* aData, size_t aBytes )
    {
        std::string path = aDir + "/" + aName;
        FILE*       fp = fopen( path.c_str(), "wb" );

        if( !fp )
            return false;

        fwrite( aData, 1, aBytes, fp );
        fclose( fp );
        return true;
    };

    if( !writeBin( "nodes.bin", m_nodes.data(), m_nodes.size() * 4 )
        || !writeBin( "prims.bin", m_prims.data(), m_prims.size() * 4 )
        || !writeBin( "data.bin", m_data.data(), m_data.size() * 4 ) )
    {
        return false;
    }

    if( aRgba )
        writeBin( "cpu.rgba", aRgba, (size_t) aW * aH * 4 );

    std::string path = aDir + "/frame.json";
    FILE*       fp = fopen( path.c_str(), "w" );

    if( !fp )
        return false;

    auto v3 = [&]( const char* aKey, const SFVEC3F& v )
    {
        fprintf( fp, "  \"%s\": [%.9g, %.9g, %.9g],\n", aKey, v.x, v.y, v.z );
    };

    fprintf( fp, "{\n" );
    fprintf( fp, "  \"width\": %d, \"height\": %d,\n", f.width, f.height );
    fprintf( fp, "  \"cpu_w\": %d, \"cpu_h\": %d, \"cpu_x\": %d, \"cpu_y\": %d,\n", aW, aH, aOffX,
             aOffY );
    fprintf( fp, "  \"nodes\": %d, \"perlin\": %u, \"unsupported\": %zu,\n", NodeCount(),
             m_perlinOffset, m_unsupported );
    fprintf( fp, "  \"disp\": [%.9g, %.9g],\n", f.disp.x, f.disp.y );
    v3( "camNC", f.camNC );
    v3( "camHalfRight", f.camHalfRight );
    v3( "camHalfUp", f.camHalfUp );
    v3( "camPos", f.camPos );
    v3( "camDir", f.camDir );
    v3( "bgTop", f.bgTop );
    v3( "bgBottom", f.bgBottom );
    fprintf( fp, "  \"ortho\": %d, \"shadows\": %d, \"shadowSamples\": %d, \"spreadShadows\": %.9g,\n",
             f.ortho ? 1 : 0, f.shadows ? 1 : 0, f.shadowSamples, f.spreadShadows );
    fprintf( fp, "  \"reflections\": %d, \"refractions\": %d, \"spreadReflections\": %.9g, "
                 "\"spreadRefractions\": %.9g,\n",
             f.reflections ? 1 : 0, f.refractions ? 1 : 0, f.spreadReflections,
             f.spreadRefractions );
    fprintf( fp, "  \"antiAliasing\": %d, \"srgb\": %d,\n", f.antiAliasing ? 1 : 0, f.srgb ? 1 : 0 );
    fprintf( fp, "  \"hitOffset\": %.9g, \"refrOffset\": %.9g, \"bevelThickness\": %.9g, "
                 "\"bevelExtentFactor\": %.9g,\n",
             f.hitOffset, f.refrOffset, f.bevelThickness, f.bevelExtentFactor );
    fprintf( fp, "  \"unsupported_types\": {" );

    for( auto it = m_unsupportedTypes.begin(); it != m_unsupportedTypes.end(); ++it )
        fprintf( fp, "%s\"%s\": %d", it == m_unsupportedTypes.begin() ? "" : ", ",
                 it->first.c_str(), it->second );

    fprintf( fp, "},\n" );
    fprintf( fp, "  \"lights\": [\n" );

    for( size_t i = 0; i < f.lights.size(); ++i )
    {
        const RT_GPU_LIGHT& l = f.lights[i];
        fprintf( fp, "    {\"type\": %d, \"vec\": [%.9g, %.9g, %.9g], \"color\": [%.9g, %.9g, %.9g], "
                     "\"cast\": %d}%s\n",
                 l.type, l.vec.x, l.vec.y, l.vec.z, l.color.r, l.color.g, l.color.b,
                 l.castShadows ? 1 : 0, i + 1 < f.lights.size() ? "," : "" );
    }

    fprintf( fp, "  ]\n}\n" );
    fclose( fp );
    return true;
}

/*
 * Uniform grid over a CSG item: for every cell, the indices (into the CSG B list) of the subtracted
 * shapes whose bounding box overlaps the cell.  The shader then only tests the B shapes of the cell
 * that contains the query point instead of the whole list (zones can subtract hundreds of holes).
 * Exact: a B shape can only contain a point that lies inside its bounding box.
 *
 * Layout (right after offB[]): gx, gy, minX, minY, invCellX, invCellY, cellStart[gx*gy+1], items[].
 * gx == 0 means "no grid, test the whole list".
 */
void RT_GPU_SCENE::writeCsgGrid( const BBOX_2D& aBox, const std::vector<const OBJECT_2D*>& aB )
{
    const size_t n = aB.size();
    const SFVEC2F mn = aBox.Min();
    const SFVEC2F ext = aBox.Max() - aBox.Min();

    if( n < 8 || ext.x <= 0.0f || ext.y <= 0.0f )
    {
        putU( 0 );
        putU( 0 );
        putF2( 0.0f, 0.0f );
        putF2( 0.0f, 0.0f );
        putU( 0 );   // cellStart[0]
        return;
    }

    // About 2 cells per subtracted shape, keeping the cells roughly square, capped at 64 x 64
    const float target = std::min( 4096.0f, 2.0f * (float) n );
    const float aspect = ext.x / ext.y;
    int gx = std::clamp( (int) std::lround( std::sqrt( target * aspect ) ), 1, 64 );
    int gy = std::clamp( (int) std::lround( std::sqrt( target / aspect ) ), 1, 64 );
    const float invX = (float) gx / ext.x;
    const float invY = (float) gy / ext.y;

    std::vector<std::vector<uint32_t>> cells( (size_t) gx * gy );

    for( size_t k = 0; k < n; ++k )
    {
        const BBOX_2D& b = aB[k]->GetBBox();
        int x0 = std::clamp( (int) std::floor( ( b.Min().x - mn.x ) * invX ), 0, gx - 1 );
        int x1 = std::clamp( (int) std::floor( ( b.Max().x - mn.x ) * invX ), 0, gx - 1 );
        int y0 = std::clamp( (int) std::floor( ( b.Min().y - mn.y ) * invY ), 0, gy - 1 );
        int y1 = std::clamp( (int) std::floor( ( b.Max().y - mn.y ) * invY ), 0, gy - 1 );

        for( int y = y0; y <= y1; ++y )
            for( int x = x0; x <= x1; ++x )
                cells[(size_t) y * gx + x].push_back( (uint32_t) k );
    }

    putU( (uint32_t) gx );
    putU( (uint32_t) gy );
    putF2( mn.x, mn.y );
    putF2( invX, invY );

    uint32_t acc = 0;

    for( const auto& c : cells )
    {
        putU( acc );
        acc += (uint32_t) c.size();
    }

    putU( acc );

    for( const auto& c : cells )
        for( uint32_t k : c )
            putU( k );

    m_gridCells += cells.size();
    m_gridItems += acc;
}
