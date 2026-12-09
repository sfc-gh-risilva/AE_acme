import { callAnalyst, AnalystError } from '@/lib/analyst';
import { findSection } from '@/lib/sections';
import { callersRightsActive, withCaller } from '@/lib/run-as';

export const dynamic = 'force-dynamic';

/** Diagnostics: can this deployment reach Cortex Analyst as the viewer? Open /api/analyst/check. */
export async function GET() {
  const section = findSection('access');
  if (!section) return Response.json({ error: 'No section.' }, { status: 500 });
  try {
    const out = await withCaller(async (client) => {
      const who = await client.query<{ U: string; R: string }>(
        'SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R',
      );
      const reply = await callAnalyst(client, section, [
        { role: 'user', content: [{ type: 'text', text: 'How many branches are there?' }] },
      ]);
      return {
        user: who.rows[0]?.U,
        role: who.rows[0]?.R,
        requestId: reply.requestId,
        blocks: reply.content.map((c) => c.type),
      };
    });
    return Response.json({ ok: true, callersRightsActive: callersRightsActive(), ...out });
  } catch (error) {
    if (error instanceof AnalystError) {
      return Response.json(
        { ok: false, error: error.message, hint: error.hint },
        { status: error.status },
      );
    }
    console.error('[analyst/check]', error);
    return Response.json({ ok: false, error: 'Check failed.' }, { status: 500 });
  }
}
