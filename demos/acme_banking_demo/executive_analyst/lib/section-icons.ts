import type { SectionSlug } from '@/lib/sections';
import {
  HeartPulse,
  LayoutDashboard,
  Lock,
  MapPinned,
  Scale,
  ShieldAlert,
  TrendingUp,
  Users,
  type LucideIcon,
} from 'lucide-react';

export const SECTION_ICONS: Record<SectionSlug, LucideIcon> = {
  network: MapPinned,
  summary: LayoutDashboard,
  growth: TrendingUp,
  risk: ShieldAlert,
  service: HeartPulse,
  customers: Users,
  protection: Lock,
  access: Scale,
};
