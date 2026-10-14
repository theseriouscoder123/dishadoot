#pragma once
#include "corridor.h"

namespace mesh {

// Trails compiled into the firmware. Config selects one by index, so no GPX
// transfer is needed over the air. Coordinates are near Pune.
namespace trails {

inline constexpr GeoPoint RIDGE_LINE_PTS[] = {
    {18.5200, 73.8560}, {18.5209, 73.8560}, {18.5218, 73.8560}, {18.5227, 73.8560},
    {18.5236, 73.8560}, {18.5245, 73.8560}, {18.5254, 73.8560}, {18.5263, 73.8560},
    {18.5272, 73.8560}, {18.5281, 73.8560}, {18.5290, 73.8560},
};

inline constexpr GeoPoint VALLEY_LOOP_PTS[] = {
    {18.5200, 73.8560}, {18.5209, 73.8560}, {18.5218, 73.8560}, {18.5227, 73.8560},
    {18.5236, 73.8560}, {18.5245, 73.8560}, {18.5245, 73.8569}, {18.5245, 73.8579},
    {18.5245, 73.8588}, {18.5245, 73.8598}, {18.5245, 73.8607}, {18.5254, 73.8607},
    {18.5263, 73.8607}, {18.5272, 73.8607},
};

// Legs sit ~74 m apart, inside the 100 m corridor. A hiker on one leg is
// therefore "in path" relative to the neighbouring leg too — the known
// switchback weakness of a 2D corridor check, worth demoing honestly.
inline constexpr GeoPoint SWITCHBACK_PTS[] = {
    {18.5200, 73.8560}, {18.5205, 73.8567}, {18.5210, 73.8560}, {18.5215, 73.8567},
    {18.5220, 73.8560}, {18.5225, 73.8567}, {18.5230, 73.8560}, {18.5235, 73.8567},
    {18.5240, 73.8560},
};

inline constexpr Trail ALL[] = {
    {"Ridge Line",  RIDGE_LINE_PTS,  sizeof(RIDGE_LINE_PTS)  / sizeof(GeoPoint)},
    {"Valley Loop", VALLEY_LOOP_PTS, sizeof(VALLEY_LOOP_PTS) / sizeof(GeoPoint)},
    {"Switchback",  SWITCHBACK_PTS,  sizeof(SWITCHBACK_PTS)  / sizeof(GeoPoint)},
};

inline constexpr size_t COUNT = sizeof(ALL) / sizeof(Trail);

inline const Trail& byIndex(size_t i) { return ALL[i < COUNT ? i : 0]; }

} // namespace trails
} // namespace mesh
