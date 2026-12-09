import { describe, expect, it } from 'vitest';
import { MAP_HEIGHT, MAP_WIDTH, basemap, branchLatLon, hasCity } from '../../lib/geo';

// Cities in PROD_ACME.GOLD.DIM_BRANCH (SELECT DISTINCT COUNTRY_CODE, CITY).
const CITIES: Record<string, string[]> = {
  AR: ['Buenos Aires', 'Cordoba', 'La Plata', 'Mar del Plata', 'Mendoza', 'Neuquen', 'Resistencia', 'Rosario', 'Salta', 'San Juan', 'Santa Fe', 'Tucuman'],
  BR: ['Belem', 'Belo Horizonte', 'Brasilia', 'Curitiba', 'Fortaleza', 'Goiania', 'Manaus', 'Porto Alegre', 'Recife', 'Rio de Janeiro', 'Salvador', 'Sao Paulo'],
  CL: ['Antofagasta', 'Arica', 'Concepcion', 'Iquique', 'La Serena', 'Puerto Montt', 'Punta Arenas', 'Rancagua', 'Santiago', 'Talca', 'Temuco', 'Valparaiso'],
  CO: ['Barranquilla', 'Bogota', 'Bucaramanga', 'Cali', 'Cartagena', 'Cucuta', 'Ibague', 'Manizales', 'Medellin', 'Pereira', 'Santa Marta', 'Villavicencio'],
  CR: ['Alajuela', 'Cartago', 'Heredia', 'Liberia', 'Limon', 'Puntarenas', 'San Carlos', 'San Jose'],
  HN: ['Choloma', 'La Ceiba', 'San Pedro Sula', 'Tegucigalpa'],
  MX: ['Cancun', 'Chihuahua', 'Guadalajara', 'Leon', 'Merida', 'Mexico City', 'Monterrey', 'Puebla', 'Queretaro', 'Tijuana', 'Toluca', 'Veracruz'],
  PA: ['Chitre', 'Colon', 'David', 'La Chorrera', 'Panama City', 'Santiago'],
  PE: ['Arequipa', 'Ayacucho', 'Cajamarca', 'Chiclayo', 'Cusco', 'Huancayo', 'Iquitos', 'Lima', 'Piura', 'Pucallpa', 'Tacna', 'Trujillo'],
  UY: ['Maldonado', 'Montevideo', 'Paysandu', 'Punta del Este', 'Rivera', 'Salto'],
};

describe('geo lookup', () => {
  it('has coordinates for every city a branch can sit in', () => {
    for (const [country, cities] of Object.entries(CITIES)) {
      for (const city of cities) expect(hasCity(country, city), `${country} ${city}`).toBe(true);
    }
  });

  it('nudges a branch the same way every time and by less than a third of a degree', () => {
    const [lat, lon] = branchLatLon('CO', 'Bogota', 42);
    expect(branchLatLon('CO', 'Bogota', 42)).toEqual([lat, lon]);
    expect(Math.abs(lat - 4.71)).toBeLessThan(0.3);
    expect(Math.abs(lon + 74.07)).toBeLessThan(0.3);
    expect(branchLatLon('CO', 'Bogota', 43)).not.toEqual([lat, lon]);
  });

  it('falls back to the country when a city is missing', () => {
    const [lat] = branchLatLon('PE', 'Nowhere', 1);
    expect(Math.abs(lat + 12.05)).toBeLessThan(0.5);
  });
});

describe('basemap', () => {
  const map = basemap();

  it('draws the ten countries ACME operates in', () => {
    const codes = map.countries.map((c) => c.code).filter(Boolean).sort();
    expect(codes).toEqual(['AR', 'BR', 'CL', 'CO', 'CR', 'HN', 'MX', 'PA', 'PE', 'UY']);
  });

  it('keeps every branch inside the picture', () => {
    for (const [country, cities] of Object.entries(CITIES)) {
      for (const city of cities) {
        const [x, y] = map.project(...branchLatLon(country, city, 1));
        expect(x, `${city} x`).toBeGreaterThan(0);
        expect(x, `${city} x`).toBeLessThan(MAP_WIDTH);
        expect(y, `${city} y`).toBeGreaterThan(0);
        expect(y, `${city} y`).toBeLessThan(MAP_HEIGHT);
      }
    }
  });

  it('places cities where the geography says', () => {
    const at = (c: string, city: string) => map.project(...(branchLatLon(c, city, 1) as [number, number]));
    expect(at('MX', 'Mexico City')[1]).toBeLessThan(at('AR', 'Buenos Aires')[1]);
    expect(at('BR', 'Rio de Janeiro')[0]).toBeGreaterThan(at('PE', 'Lima')[0]);
    expect(at('CL', 'Punta Arenas')[1]).toBeGreaterThan(at('CL', 'Arica')[1]);
  });

  it('stays small enough to send to the browser', () => {
    const bytes = map.countries.reduce((n, c) => n + c.d.length, 0);
    console.log(`basemap: ${map.countries.length} countries, ${(bytes / 1024).toFixed(0)} KB of path data`);
    expect(bytes).toBeLessThan(450 * 1024);
  });
});
