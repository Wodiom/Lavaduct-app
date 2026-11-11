import { BrandLockup } from "../components";
import "./Home.css";

/** The main window: the card column the Convert screen fills in. */
export default function Home() {
  return (
    <main className="home">
      <div className="home__column">
        <BrandLockup subtitle="Chrome extensions in Firefox" />
      </div>
    </main>
  );
}
