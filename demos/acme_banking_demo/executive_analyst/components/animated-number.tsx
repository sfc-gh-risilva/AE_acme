'use client';

import { count, pct, usd } from '@/lib/fmt';
import { useEffect, useRef, useState } from 'react';

const usdPrecise = (v: unknown) => {
  const n = Number(v);
  if (!Number.isFinite(n)) return '—';
  const abs = Math.abs(n);
  const [div, unit] = abs >= 1e9 ? [1e9, 'B'] : abs >= 1e6 ? [1e6, 'M'] : abs >= 1e3 ? [1e3, 'k'] : [1, ''];
  return `${n < 0 ? '-' : ''}$${(abs / div).toFixed(div === 1 ? 0 : 2)}${unit}`;
};

const FORMAT = { usd, usdPrecise, pct, count } as const;

/** A figure that counts up from zero once, when it first scrolls into view. Reduced motion: no animation. */
export function AnimatedNumber({
  value,
  unit,
  duration = 1100,
}: {
  value: number;
  unit: keyof typeof FORMAT;
  duration?: number;
}) {
  const [shown, setShown] = useState(value);
  const ref = useRef<HTMLSpanElement>(null);

  useEffect(() => {
    const node = ref.current;
    if (!node || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    let frame = 0;
    let started = false;
    const run = () => {
      if (started) return;
      started = true;
      const t0 = performance.now();
      const tick = (now: number) => {
        const t = Math.min(1, (now - t0) / duration);
        const eased = 1 - Math.pow(1 - t, 3);
        setShown(value * eased);
        if (t < 1) frame = requestAnimationFrame(tick);
      };
      setShown(0);
      frame = requestAnimationFrame(tick);
    };
    const observer = new IntersectionObserver((entries) => entries.some((e) => e.isIntersecting) && run(), {
      threshold: 0.4,
    });
    observer.observe(node);
    return () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
    };
  }, [value, duration]);

  return (
    <span ref={ref} className="tnum">
      {FORMAT[unit](shown)}
    </span>
  );
}
