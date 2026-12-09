import { AnalystError, ask } from '@/lib/analyst';
import { withCaller } from '@/lib/run-as';

export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  let body: { section?: unknown; messages?: unknown; branch?: unknown };
  try {
    body = await request.json();
  } catch {
    return Response.json({ error: 'Send a JSON body.' }, { status: 400 });
  }
  const branch =
    typeof body.branch === 'number' && Number.isInteger(body.branch) ? body.branch : null;
  try {
    const reply = await withCaller((client) =>
      ask(client, String(body.section ?? ''), body.messages, branch),
    );
    return Response.json(reply);
  } catch (error) {
    if (error instanceof AnalystError) {
      return Response.json({ error: error.message, hint: error.hint }, { status: error.status });
    }
    console.error('[analyst] unexpected', error);
    return Response.json({ error: 'The question could not be answered.' }, { status: 500 });
  }
}
