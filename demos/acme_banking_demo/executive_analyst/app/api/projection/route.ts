import { shortError } from '@/lib/sv';
import { withCaller } from '@/lib/run-as';

export const dynamic = 'force-dynamic';

/** Reads a projection-protected column as the viewer, to show the policy answering. */
export async function POST() {
  try {
    await withCaller(async (client) => {
      await client.query('SELECT NATIONAL_ID FROM PROD_ACME.SILVER.INT_CUSTOMERS LIMIT 1');
      return {};
    });
    return Response.json({ allowed: true });
  } catch (error) {
    return Response.json({ allowed: false, message: shortError(error) });
  }
}
