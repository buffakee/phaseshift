// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Copied from Cybercenter's src/demo.rs (commit 6ac7154; see ../README.md and
// ../NOTICE): the made-up aircraft of `--demo`, unchanged. Nothing is fetched in demo
// mode. Puck kept only this function.

use crate::model::*;

pub fn aircraft(seed: u64, tick: u64, count: usize) -> Vec<Point> {
    use crate::orbit::{add, direction, dot, scale};
    // Illustrative air corridors keep demo positions and heading vectors consistent.
    let routes = [
        ((37.62, -122.38), (51.47, -0.45), "United States"),
        ((35.55, 139.78), (1.36, 103.99), "Japan"),
        ((-33.94, 151.18), (-36.99, 174.79), "Australia"),
        ((-23.43, -46.47), (38.77, -9.13), "Brazil"),
        ((50.04, 8.56), (25.25, 55.36), "Germany"),
        ((6.58, 3.32), (-26.13, 28.24), "Nigeria"),
        ((40.64, -73.78), (19.44, -99.07), "United States"),
        ((22.31, 113.92), (28.56, 77.10), "China"),
    ];
    (0..count)
        .map(|i| {
            let ((lat, lon), (dest_lat, dest_lon), country) = routes[i % routes.len()];
            let a = direction(lat, lon);
            let b = direction(dest_lat, dest_lon);
            let distance = dot(a, b).clamp(-1., 1.).acos();
            let t = ((seed % 97) as f64 / 97. + i as f64 * 0.618 + tick as f64 / 24000.).fract();
            let xyz = scale(
                add(
                    scale(a, ((1. - t) * distance).sin()),
                    scale(b, (t * distance).sin()),
                ),
                1. / distance.sin(),
            );
            let lat = xyz[2].asin().to_degrees();
            let lon = xyz[1].atan2(xyz[0]).to_degrees();
            let east = direction(0., lon + 90.);
            let north = crate::orbit::cross(xyz, east);
            let heading = dot(b, east)
                .atan2(dot(b, north))
                .to_degrees()
                .rem_euclid(360.);
            let value = 218. + ((seed.wrapping_add(i as u64 * 13)) % 34) as f64;
            let label = ["CC", "NEX", "ARGO", "VTR", "AER", "SKY"][i % 6];
            Point {
                lat,
                lon,
                label: format!("{label}{}", 201 + i * 11),
                value,
                aircraft: Some(
                    Aircraft {
                        icao: format!("{:06X}", 0xF00000 + i),
                        country: country.into(),
                        altitude_m: Some(10100. + i as f64 * 27.),
                        heading: Some(heading),
                        speed_ms: Some(value),
                        on_ground: Some(false),
                    }
                    .into(),
                ),
                ..Point::default()
            }
        })
        .collect()
}
