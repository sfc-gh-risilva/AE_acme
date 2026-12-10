import { AgentApiError, callAgent, sanitizeAgentMessages } from '@/lib/agent';
import { withCaller } from '@/lib/run-as';

export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  let body: { agentId?: unknown; messages?: unknown };
  try {
    body = await request.json();
  } catch {
    return Response.json({ error: 'Send a JSON body.' }, { status: 400 });
  }
  if (typeof body.agentId !== 'string' || !body.agentId) {
    return Response.json({ error: 'Pick an agent first.' }, { status: 400 });
  }
  try {
    const messages = sanitizeAgentMessages(body.messages);
    const reply = await withCaller((client) => callAgent(client, body.agentId as string, messages));
    return Response.json(reply);
  } catch (error) {
    if (error instanceof AgentApiError) {
      return Response.json({ error: error.message, hint: error.hint }, { status: error.status });
    }
    console.error('[agent] unexpected', error);
    return Response.json({ error: 'The question could not be answered.' }, { status: 500 });
  }
}
