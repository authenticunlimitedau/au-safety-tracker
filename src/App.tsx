import { useEffect, useState } from 'react';
import { SafetyTrackerPanel } from './components/SafetyTrackerPanel';

export default function App() {
  const [isOnline, setIsOnline] = useState(() => (typeof navigator !== 'undefined' ? navigator.onLine : true));

  useEffect(() => {
    const on = () => setIsOnline(true);
    const off = () => setIsOnline(false);
    window.addEventListener('online', on);
    window.addEventListener('offline', off);
    return () => {
      window.removeEventListener('online', on);
      window.removeEventListener('offline', off);
    };
  }, []);

  return (
    <div className="min-h-screen flex flex-col bg-[#09090d] text-[#f5f3ee]">
      <header className="au-glass border-b border-amber-400/20 px-5 py-3 flex items-center justify-between">
        <div>
          <h1 className="text-base font-bold text-amber-300">Omni Safety Suite v2.0 — AU Safety Tracker</h1>
          <p className="text-xs text-amber-200/70">Standalone MIT Application · Mountable into AU-OS via Separate Apps Registry</p>
        </div>
        <span className={`rounded-full px-2.5 py-1 text-xs font-semibold ${isOnline ? 'bg-emerald-500/20 text-emerald-300' : 'bg-amber-500/20 text-amber-300'}`}>
          {isOnline ? 'Online' : 'Offline Local Mode'}
        </span>
      </header>
      <main className="flex-1 w-full max-w-6xl mx-auto p-4 sm:p-6">
        <SafetyTrackerPanel isOnline={isOnline} />
      </main>
    </div>
  );
}
