import { beforeEach, describe, expect, it, vi } from 'vitest';
import { POST } from '../../app/api/analyst/route';
import { isReadOnlySql, sanitizeMessages, withScope } from '../../lib/analyst';

const mocks = vi.hoisted(() => {
  const callerQuery = vi.fn();
  const callerFetch = vi.fn();
  return {
    ownerQuery: vi.fn(),
    ownerFetch: vi.fn(),
    callerQuery,
    callerFetch,
    asCaller: vi.fn(async () => ({ query: callerQuery, fetch: callerFetch })),
  };
});

vi.mock('../../lib/snowflake', () => ({
  snowflake: { query: mocks.ownerQuery, fetch: mocks.ownerFetch },
  asCaller: mocks.asCaller,
}));

const reply = (body: unknown, status = 200) => ({
  ok: status < 400,
  status,
  headers: { get: (name: string) => (name === 'X-Snowflake-Request-Id' ? 'req-1' : null) },
  text: async () => (typeof body === 'string' ? body : JSON.stringify(body)),
});

const post = (body: unknown) =>
  POST(new Request('http://app/api/analyst', { method: 'POST', body: JSON.stringify(body) }));

const question = [{ role: 'user', content: [{ type: 'text', text: 'Revenue by month?' }] }];

describe('SQL guard', () => {
  it('accepts a single SELECT or WITH statement', () => {
    expect(isReadOnlySql('SELECT 1')).toBe(true);
    expect(isReadOnlySql('  with a as (select 1) select * from a;')).toBe(true);
  });

  it('rejects writes and stacked statements', () => {
    expect(isReadOnlySql('DROP TABLE t')).toBe(false);
    expect(isReadOnlySql('SELECT 1; DROP TABLE t')).toBe(false);
    expect(isReadOnlySql('INSERT INTO t SELECT 1')).toBe(false);
  });
});

describe('conversation handling', () => {
  it('keeps only text from the user and text or sql from the analyst', () => {
    const out = sanitizeMessages([
      { role: 'user', content: [{ type: 'text', text: 'a' }, { type: 'sql', statement: 'DROP TABLE t' }] },
      { role: 'analyst', content: [{ type: 'sql', statement: 'SELECT 1' }, { type: 'suggestions', suggestions: ['x'] }] },
      { role: 'user', content: [{ type: 'text', text: 'b' }] },
    ]);
    expect(out[0].content).toEqual([{ type: 'text', text: 'a' }]);
    expect(out[1].content).toEqual([{ type: 'sql', statement: 'SELECT 1' }]);
  });

  it('requires the last message to come from the user', () => {
    expect(() => sanitizeMessages([{ role: 'analyst', content: [{ type: 'text', text: 'a' }] }])).toThrow();
  });

  it('adds the branch to the last question only when scoped', () => {
    const messages = sanitizeMessages(question);
    expect(withScope(messages, null)).toEqual(messages);
    const scoped = withScope(messages, 12);
    expect(JSON.stringify(scoped)).toContain('BRANCH_ID = 12');
  });
});

describe('POST /api/analyst', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('asks Analyst with the section views and runs the SQL as the caller', async () => {
    mocks.callerFetch.mockResolvedValueOnce(
      reply({ message: { content: [{ type: 'text', text: 'Here you go' }, { type: 'sql', statement: 'SELECT 1 AS N' }] } }),
    );
    mocks.callerQuery.mockResolvedValueOnce({ rows: [{ N: '1' }], columns: [{ name: 'N' }] });

    const response = await post({ section: 'summary', messages: question });
    const json = await response.json();

    expect(response.status).toBe(200);
    expect(json.requestId).toBe('req-1');
    expect(json.results[0]).toMatchObject({ columns: ['N'], rows: [{ N: '1' }], truncated: false });

    const [path, init] = mocks.callerFetch.mock.calls[0];
    expect(path).toBe('/api/v2/cortex/analyst/message');
    expect(JSON.parse(init.body).semantic_models).toEqual([
      { semantic_view: 'PROD_ACME.GOLD.SV_EXEC_BANK_360' },
      { semantic_view: 'PROD_ACME.GOLD.SV_FIN_BRANCH_BUDGET' },
      { semantic_view: 'PROD_ACME.GOLD.SV_FIN_DAILY_KPIS' },
    ]);
    expect(mocks.ownerQuery).not.toHaveBeenCalled();
    expect(mocks.ownerFetch).not.toHaveBeenCalled();
  });

  it('does not run SQL that is not a single SELECT', async () => {
    mocks.callerFetch.mockResolvedValueOnce(
      reply({ message: { content: [{ type: 'sql', statement: 'DROP TABLE PROD_ACME.GOLD.DIM_CUSTOMER' }] } }),
    );
    const json = await (await post({ section: 'risk', messages: question })).json();
    expect(json.results[0].error).toMatch(/single SELECT/);
    expect(mocks.callerQuery).not.toHaveBeenCalled();
  });

  it('reports a query failure on the result and keeps the answer', async () => {
    mocks.callerFetch.mockResolvedValueOnce(reply({ message: { content: [{ type: 'sql', statement: 'SELECT X FROM T' }] } }));
    mocks.callerQuery.mockRejectedValueOnce(new Error('Insufficient privileges\nsecond line'));
    const response = await post({ section: 'growth', messages: question });
    expect(response.status).toBe(200);
    expect((await response.json()).results[0].error).toBe('Insufficient privileges');
  });

  it('maps a refused Analyst call to a clear message', async () => {
    mocks.callerFetch.mockResolvedValueOnce(reply('forbidden', 403));
    const response = await post({ section: 'summary', messages: question });
    const json = await response.json();
    expect(response.status).toBe(502);
    expect(json.error).toMatch(/refused/);
    expect(json.hint).toMatch(/CORTEX_USER/);
  });

  it('explains a network failure', async () => {
    mocks.callerFetch.mockRejectedValueOnce(new Error('getaddrinfo ENOTFOUND'));
    const json = await (await post({ section: 'summary', messages: question })).json();
    expect(json.error).toMatch(/could not reach/);
    expect(json.hint).toMatch(/external access/);
  });

  it('rejects an unknown section and an empty body', async () => {
    expect((await post({ section: 'nope', messages: question })).status).toBe(404);
    expect((await post({ section: 'summary', messages: [] })).status).toBe(400);
    expect(mocks.callerFetch).not.toHaveBeenCalled();
  });

  it('never falls back to owner rights when the caller view fails', async () => {
    mocks.asCaller.mockRejectedValueOnce(new Error('CALLER_CONTEXT_REQUIRED'));
    const response = await post({ section: 'summary', messages: question });
    expect(response.status).toBe(500);
    expect(mocks.ownerQuery).not.toHaveBeenCalled();
    expect(mocks.ownerFetch).not.toHaveBeenCalled();
  });
});
