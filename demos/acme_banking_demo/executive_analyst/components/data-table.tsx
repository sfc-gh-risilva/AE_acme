import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { formatDate, formatDateTime, formatValue } from '@/lib/format';
import type { Row } from '@/lib/sv';
import { Link2 } from 'lucide-react';
import Link from 'next/link';

export type Column = {
  key: string;
  label: string;
  kind?: 'text' | 'number' | 'date' | 'datetime' | 'bool';
  format?: (value: unknown) => string;
  href?: (row: Row) => string;
};

function cell(column: Column, value: unknown): string {
  if (column.format) return column.format(value);
  switch (column.kind) {
    case 'date':
      return formatDate(value);
    case 'datetime':
      return formatDateTime(value);
    case 'bool':
      return value === true || value === 'true' ? 'Yes' : value === false || value === 'false' ? 'No' : '—';
    default:
      return formatValue(value);
  }
}

export function DataTable({
  rows,
  columns,
  caption,
}: {
  rows: Row[];
  columns: Column[];
  caption: string;
}) {
  return (
    <div className="max-h-[28rem] overflow-auto">
      <Table striped>
        <caption className="sr-only">{caption}</caption>
        <TableHeader className="sticky top-0 bg-background">
          <TableRow>
            {columns.map((c) => (
              <TableHead key={c.key} numeric={c.kind === 'number'} scope="col">
                {c.label}
              </TableHead>
            ))}
          </TableRow>
        </TableHeader>
        <TableBody>
          {rows.map((row, i) => (
            <TableRow key={i}>
              {columns.map((c) => {
                const text = cell(c, row[c.key]);
                return (
                  <TableCell key={c.key} numeric={c.kind === 'number'}>
                    {c.href ? (
                      <Link
                        href={c.href(row)}
                        scroll={false}
                        className="inline-flex items-center gap-1 underline decoration-brand/60 underline-offset-2 hover:decoration-brand"
                      >
                        {text}
                        <Link2 className="h-3 w-3" aria-hidden />
                      </Link>
                    ) : (
                      text
                    )}
                  </TableCell>
                );
              })}
            </TableRow>
          ))}
        </TableBody>
      </Table>
    </div>
  );
}
