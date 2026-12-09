import { geoMercator, geoPath, type GeoProjection } from 'd3-geo';
import type { Feature, FeatureCollection, Geometry } from 'geojson';
import { feature } from 'topojson-client';
import type { GeometryCollection, Topology } from 'topojson-specification';
import countries from 'world-atlas/countries-50m.json';

/** [latitude, longitude] of the cities where ACME has branches. */
export const CITY_COORDS: Record<string, Record<string, [number, number]>> = {
  AR: {
    'Buenos Aires': [-34.6, -58.38], Cordoba: [-31.42, -64.18], 'La Plata': [-34.92, -57.95],
    'Mar del Plata': [-38.0, -57.55], Mendoza: [-32.89, -68.84], Neuquen: [-38.95, -68.06],
    Resistencia: [-27.46, -58.98], Rosario: [-32.95, -60.64], Salta: [-24.78, -65.41],
    'San Juan': [-31.54, -68.54], 'Santa Fe': [-31.63, -60.7], Tucuman: [-26.81, -65.22],
  },
  BR: {
    Belem: [-1.46, -48.5], 'Belo Horizonte': [-19.92, -43.94], Brasilia: [-15.79, -47.88],
    Curitiba: [-25.43, -49.27], Fortaleza: [-3.73, -38.53], Goiania: [-16.68, -49.25],
    Manaus: [-3.12, -60.02], 'Porto Alegre': [-30.03, -51.23], Recife: [-8.05, -34.88],
    'Rio de Janeiro': [-22.91, -43.17], Salvador: [-12.97, -38.5], 'Sao Paulo': [-23.55, -46.63],
  },
  CL: {
    Antofagasta: [-23.65, -70.4], Arica: [-18.48, -70.31], Concepcion: [-36.83, -73.05],
    Iquique: [-20.21, -70.15], 'La Serena': [-29.9, -71.25], 'Puerto Montt': [-41.47, -72.94],
    'Punta Arenas': [-53.16, -70.91], Rancagua: [-34.17, -70.74], Santiago: [-33.45, -70.67],
    Talca: [-35.43, -71.66], Temuco: [-38.74, -72.6], Valparaiso: [-33.05, -71.62],
  },
  CO: {
    Barranquilla: [10.96, -74.8], Bogota: [4.71, -74.07], Bucaramanga: [7.12, -73.12],
    Cali: [3.45, -76.53], Cartagena: [10.39, -75.48], Cucuta: [7.89, -72.51], Ibague: [4.44, -75.23],
    Manizales: [5.07, -75.52], Medellin: [6.24, -75.58], Pereira: [4.81, -75.69],
    'Santa Marta': [11.24, -74.2], Villavicencio: [4.15, -73.64],
  },
  CR: {
    Alajuela: [10.02, -84.21], Cartago: [9.86, -83.92], Heredia: [9.99, -84.12], Liberia: [10.63, -85.44],
    Limon: [9.99, -83.04], Puntarenas: [9.98, -84.83], 'San Carlos': [10.32, -84.43], 'San Jose': [9.93, -84.08],
  },
  HN: {
    Choloma: [15.61, -87.95], 'La Ceiba': [15.78, -86.8], 'San Pedro Sula': [15.5, -88.03],
    Tegucigalpa: [14.07, -87.19],
  },
  MX: {
    Cancun: [21.16, -86.85], Chihuahua: [28.63, -106.07], Guadalajara: [20.67, -103.35], Leon: [21.12, -101.68],
    Merida: [20.97, -89.62], 'Mexico City': [19.43, -99.13], Monterrey: [25.69, -100.32], Puebla: [19.04, -98.21],
    Queretaro: [20.59, -100.39], Tijuana: [32.51, -117.04], Toluca: [19.29, -99.65], Veracruz: [19.17, -96.13],
  },
  PA: {
    Chitre: [7.96, -80.43], Colon: [9.36, -79.9], David: [8.43, -82.43], 'La Chorrera': [8.88, -79.78],
    'Panama City': [8.98, -79.52], Santiago: [8.1, -80.98],
  },
  PE: {
    Arequipa: [-16.41, -71.54], Ayacucho: [-13.16, -74.22], Cajamarca: [-7.16, -78.5], Chiclayo: [-6.77, -79.84],
    Cusco: [-13.53, -71.97], Huancayo: [-12.07, -75.21], Iquitos: [-3.75, -73.25], Lima: [-12.05, -77.04],
    Piura: [-5.19, -80.63], Pucallpa: [-8.38, -74.55], Tacna: [-18.01, -70.25], Trujillo: [-8.11, -79.03],
  },
  UY: {
    Maldonado: [-34.91, -54.96], Montevideo: [-34.9, -56.16], Paysandu: [-32.32, -58.08],
    'Punta del Este': [-34.96, -54.95], Rivera: [-30.9, -55.55], Salto: [-31.39, -57.96],
  },
};

/** ISO 3166 numeric codes used by world-atlas, for the ten countries ACME operates in. */
export const COUNTRY_IDS: Record<string, string> = {
  AR: '032', BR: '076', CL: '152', CO: '170', CR: '188', HN: '340', MX: '484', PA: '591', PE: '604', UY: '858',
};
const CODE_BY_ID = Object.fromEntries(Object.entries(COUNTRY_IDS).map(([code, id]) => [id, code]));

/** Fallback point per country when a city is not in the lookup. */
const COUNTRY_CENTER: Record<string, [number, number]> = {
  AR: [-34.6, -58.38], BR: [-15.79, -47.88], CL: [-33.45, -70.67], CO: [4.71, -74.07], CR: [9.93, -84.08],
  HN: [14.07, -87.19], MX: [19.43, -99.13], PA: [8.98, -79.52], PE: [-12.05, -77.04], UY: [-34.9, -56.16],
};

export const MAP_WIDTH = 640;
export const MAP_HEIGHT = 760;

/** Latin America from northern Mexico to Tierra del Fuego. */
const EXTENT: [[number, number], [number, number]] = [[-119, 33.5], [-33, -55.5]];

export type MapCountry = { id: string; code: string | null; name: string; d: string };
export type Basemap = { countries: MapCountry[]; project: (lat: number, lon: number) => [number, number] };

let cached: Basemap | null = null;

/** Country outlines as SVG paths in a fixed 640 x 760 box. Built once per server process. */
export function basemap(): Basemap {
  if (cached) return cached;
  const topology = countries as unknown as Topology<{ countries: GeometryCollection }>;
  const all = feature(topology, topology.objects.countries) as FeatureCollection<Geometry, { name: string }>;
  const box: Feature<Geometry> = {
    type: 'Feature',
    properties: {},
    geometry: {
      type: 'MultiPoint',
      coordinates: [EXTENT[0], EXTENT[1], [EXTENT[0][0], EXTENT[1][1]], [EXTENT[1][0], EXTENT[0][1]]],
    },
  };
  const projection: GeoProjection = geoMercator().fitExtent(
    [[8, 8], [MAP_WIDTH - 8, MAP_HEIGHT - 8]],
    box,
  );
  const path = geoPath(projection).digits(0);
  const visible = (f: Feature<Geometry>) => {
    const [[x0, y0], [x1, y1]] = path.bounds(f);
    return x1 > 0 && y1 > 0 && x0 < MAP_WIDTH && y0 < MAP_HEIGHT;
  };
  const out: MapCountry[] = [];
  for (const f of all.features) {
    if (!visible(f)) continue;
    const d = path(f);
    if (!d) continue;
    const id = String(f.id);
    out.push({ id, code: CODE_BY_ID[id] ?? null, name: f.properties?.name ?? id, d });
  }
  cached = {
    countries: out,
    project: (lat, lon) => (projection([lon, lat]) as [number, number]) ?? [0, 0],
  };
  return cached;
}

/** Same hash for the same branch on every render, so bubbles never jump. */
function hash(n: number): number {
  let x = (n * 2654435761) >>> 0;
  x ^= x >>> 15;
  x = Math.imul(x, 2246822519) >>> 0;
  return (x >>> 0) / 4294967296;
}

/**
 * Where a branch is drawn: its city, nudged by up to 0.28 degrees (about 30 km) in a fixed direction
 * so that branches of one city sit side by side instead of on top of each other.
 */
export function branchLatLon(country: string, city: string, branchId: number): [number, number] {
  const [lat, lon] = CITY_COORDS[country]?.[city] ?? COUNTRY_CENTER[country] ?? [0, 0];
  const angle = hash(branchId) * Math.PI * 2;
  const radius = 0.06 + hash(branchId + 7919) * 0.22;
  return [lat + Math.sin(angle) * radius, lon + Math.cos(angle) * radius];
}

export function hasCity(country: string, city: string): boolean {
  return Boolean(CITY_COORDS[country]?.[city]);
}
