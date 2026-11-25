import { Ellipsis, type LucideIcon } from 'lucide-react';
import { AnimatePresence, motion } from 'motion/react';
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { cn } from './cn';

export interface MenuAction {
  label: string;
  icon?: LucideIcon;
  onSelect: () => void;
  danger?: boolean;
  disabled?: boolean;
}

/**
 * A row's actions behind a "more" button (PopupMenuButton).
 *
 * The menu is portalled to <body> with fixed positioning: rows are usually
 * `.panel`s (backdrop-filter) inside motion items (transform), and each of
 * those is its own stacking context, so an in-place absolutely positioned menu
 * would slide under the next row no matter its z-index.
 */
export function ActionMenu({ actions, label = 'Actions', trigger }: { actions: MenuAction[]; label?: string; trigger?: ReactNode }) {
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{ top?: number; bottom?: number; right: number; up: boolean } | null>(null);
  const button = useRef<HTMLButtonElement>(null);
  const menu = useRef<HTMLDivElement>(null);

  // Place the menu under the button, or above it when there is no room below.
  useLayoutEffect(() => {
    if (!open) return;
    const place = () => {
      const r = button.current?.getBoundingClientRect();
      if (!r) return;
      const h = menu.current?.offsetHeight ?? actions.length * 38 + 10;
      const gap = 6;
      const right = Math.max(8, window.innerWidth - r.right);
      const up = r.bottom + gap + h > window.innerHeight - 8 && r.top - gap - h > 8;
      setPos(up ? { bottom: window.innerHeight - r.top + gap, right, up } : { top: r.bottom + gap, right, up });
    };
    place();
    const raf = requestAnimationFrame(place); // re-measure once the menu has its real height
    return () => cancelAnimationFrame(raf);
  }, [open, actions.length]);

  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent | KeyboardEvent) => {
      if (e instanceof KeyboardEvent) {
        if (e.key === 'Escape') setOpen(false);
        return;
      }
      const t = e.target as Node;
      if (!button.current?.contains(t) && !menu.current?.contains(t)) setOpen(false);
    };
    // A fixed menu would drift away from its row on scroll, so close it instead.
    const dismiss = (e: Event) => {
      if (!menu.current?.contains(e.target as Node)) setOpen(false);
    };
    const onResize = () => setOpen(false);
    document.addEventListener('mousedown', close);
    document.addEventListener('keydown', close);
    window.addEventListener('scroll', dismiss, true);
    window.addEventListener('resize', onResize);
    return () => {
      document.removeEventListener('mousedown', close);
      document.removeEventListener('keydown', close);
      window.removeEventListener('scroll', dismiss, true);
      window.removeEventListener('resize', onResize);
    };
  }, [open]);

  return (
    <div className="relative">
      <button
        ref={button}
        type="button"
        aria-label={label}
        aria-haspopup="menu"
        aria-expanded={open}
        title={label}
        onClick={() => setOpen((o) => !o)}
        className="grid h-9 w-9 place-items-center rounded-xl text-muted transition-colors hover:bg-panel-2 hover:text-ink"
      >
        {trigger ?? <Ellipsis size={18} aria-hidden />}
      </button>
      {createPortal(
        <AnimatePresence>
          {open && (
            <motion.div
              ref={menu}
              role="menu"
              initial={{ opacity: 0, y: pos?.up ? 6 : -6, scale: 0.97 }}
              animate={{ opacity: 1, y: 0, scale: 1 }}
              exit={{ opacity: 0, y: pos?.up ? 4 : -4, scale: 0.98 }}
              transition={{ duration: 0.14 }}
              style={{ top: pos?.top, bottom: pos?.bottom, right: pos?.right ?? 0, visibility: pos ? 'visible' : 'hidden' }}
              className={cn('panel-solid fixed z-40 min-w-[184px] overflow-hidden rounded-xl p-1', pos?.up ? 'origin-bottom-right' : 'origin-top-right')}
            >
              {actions.map((a) => (
                <button
                  key={a.label}
                  type="button"
                  role="menuitem"
                  disabled={a.disabled}
                  onClick={() => {
                    setOpen(false);
                    a.onSelect();
                  }}
                  className={cn(
                    'flex w-full items-center gap-2.5 rounded-lg px-3 py-2 text-left text-[13px] font-medium transition-colors disabled:opacity-40',
                    a.danger ? 'text-danger hover:bg-danger/10' : 'text-ink hover:bg-panel-2',
                  )}
                >
                  {a.icon && <a.icon size={16} aria-hidden />}
                  {a.label}
                </button>
              ))}
            </motion.div>
          )}
        </AnimatePresence>,
        document.body,
      )}
    </div>
  );
}
