import { Suspense, lazy, useEffect, useState } from "react";
import Home from "./screens/Home";

// The gallery only exists in development builds; production drops the import.
const Gallery = import.meta.env.DEV ? lazy(() => import("./screens/Gallery")) : null;

function useHash(): string {
  const [hash, setHash] = useState(() => window.location.hash);
  useEffect(() => {
    const onChange = () => setHash(window.location.hash);
    window.addEventListener("hashchange", onChange);
    return () => window.removeEventListener("hashchange", onChange);
  }, []);
  return hash;
}

export default function App() {
  const hash = useHash();
  if (Gallery && hash === "#/gallery") {
    return (
      <Suspense fallback={null}>
        <Gallery />
      </Suspense>
    );
  }
  return <Home />;
}
