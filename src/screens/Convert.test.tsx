import { act, fireEvent, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FREE_LIMIT, type ConvertResult, type StoreRequest } from "../api";
import { addon, fakeApi, freePlan, licensed, renderWith } from "../test/fakeApi";
import Convert from "./Convert";

const storeLink = "https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh";
const storeRequest: StoreRequest = {
  id: "eimadpbcbfnmbkopoojfekhnkhdbieeh",
  source: "https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh",
  name: "Dark Reader",
};

/** A convert call the test settles by hand. */
function deferredConvert() {
  // tsconfig's lib predates Promise.withResolvers.
  let resolve!: (result: ConvertResult) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<ConvertResult>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { convert: vi.fn(() => promise), resolve, reject };
}

/** The button under the card; the empty card itself is a "Choose extension" button too. */
function chooseButton() {
  const buttons = screen.getAllByRole("button", { name: "Choose extension" });
  return buttons[buttons.length - 1];
}

function pasteIntoWindow(text: string) {
  fireEvent.paste(document.body, { clipboardData: { getData: () => text } });
}

async function pickAndConvert() {
  await screen.findByText("Drop extension here");
  pasteIntoWindow(storeLink);
  fireEvent.click(await screen.findByRole("button", { name: "Convert & Install" }));
}

afterEach(() => vi.useRealTimers());

describe("Convert", () => {
  it("starts empty: the drop card and Choose extension", async () => {
    const { api } = fakeApi();
    renderWith(api, <Convert />);
    expect(screen.getByText("Drop extension here")).toBeInTheDocument();
    expect(screen.queryByRole("textbox")).not.toBeInTheDocument();
    fireEvent.click(chooseButton());
    expect(await screen.findByRole("heading", { name: "Dark Reader" })).toBeInTheDocument();
    expect(api.pickSource).toHaveBeenCalledOnce();
    expect(screen.getByRole("button", { name: "Convert & Install" })).toBeEnabled();
  });

  it("takes a store link pasted into the window and names the card after it", async () => {
    const { api } = fakeApi();
    renderWith(api, <Convert />);
    pasteIntoWindow(storeLink);
    expect(await screen.findByRole("heading", { name: "Dark Reader" })).toBeInTheDocument();
    expect(screen.getByText("Chrome Web Store")).toBeInTheDocument();
  });

  it("ignores pasted text that isn't a store link", async () => {
    const { api } = fakeApi();
    renderWith(api, <Convert />);
    pasteIntoWindow("https://example.com");
    expect(screen.getByText("Drop extension here")).toBeInTheDocument();
    expect(api.convert).not.toHaveBeenCalled();
  });

  it("shows the running stage with the Mac copy, and Cancel goes back to empty", async () => {
    const run = deferredConvert();
    const { api, emitProgress } = fakeApi({ convert: run.convert });
    renderWith(api, <Convert />);
    await pickAndConvert();
    expect(api.convert).toHaveBeenCalledWith(
      "https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh",
    );
    expect(screen.getByRole("heading", { name: "Downloading from Chrome Web Store" })).toBeInTheDocument();

    act(() => emitProgress({ stage: "converting", fraction: 0.4, message: "" }));
    expect(screen.getByRole("heading", { name: "Converting for Firefox" })).toBeInTheDocument();
    expect(screen.getByText("Patching Chrome APIs for Firefox")).toBeInTheDocument();
    expect(screen.getByRole("progressbar", { name: "Conversion progress" })).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    expect(api.convertCancel).toHaveBeenCalledOnce();
    expect(await screen.findByText("Drop extension here")).toBeInTheDocument();
    act(() => run.reject(new Error("Conversion cancelled.")));
    await waitFor(() => expect(screen.queryByText(/Failed/)).toBeNull());
  });

  it("can't be cancelled once it's adding to Firefox", async () => {
    const run = deferredConvert();
    const { api, emitProgress } = fakeApi({ convert: run.convert });
    renderWith(api, <Convert />);
    await pickAndConvert();
    act(() => emitProgress({ stage: "installing", fraction: 0.8, message: "" }));
    expect(screen.getByRole("heading", { name: "Adding to Firefox" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Cancel" })).toBeDisabled();
  });

  it("finishes, then shows Installed in Firefox and opens the chosen Firefox", async () => {
    const run = deferredConvert();
    const { api } = fakeApi({ convert: run.convert });
    // The finishing beat runs on timers from the moment the card shows.
    vi.useFakeTimers({ shouldAdvanceTime: true });
    renderWith(api, <Convert />);
    await pickAndConvert();
    await act(async () => run.resolve({ id: "addon@darkreader.org", name: "Dark Reader", version: "4.9.96" }));
    expect(screen.getByRole("heading", { name: "Finishing up" })).toBeInTheDocument();
    act(() => vi.advanceTimersByTime(4000));
    expect(screen.getByText("Installed in Firefox")).toBeInTheDocument();
    vi.useRealTimers();
    fireEvent.click(screen.getByRole("button", { name: "Open Firefox" }));
    expect(api.openPath).toHaveBeenCalledWith("/usr/lib/firefox/firefox");
    fireEvent.click(screen.getByRole("button", { name: "Convert another" }));
    expect(screen.getByText("Drop extension here")).toBeInTheDocument();
  });

  it("says when the add-on arrives later", async () => {
    const run = deferredConvert();
    const { api } = fakeApi({ convert: run.convert });
    // The finishing beat runs on timers from the moment the card shows.
    vi.useFakeTimers({ shouldAdvanceTime: true });
    renderWith(api, <Convert />);
    await pickAndConvert();
    await act(async () =>
      run.resolve({
        id: "a",
        name: "Dark Reader",
        version: "1",
        pending: true,
        arrivalNote: "Arrives the next time you open Firefox.",
      }),
    );
    act(() => vi.advanceTimersByTime(4000));
    expect(screen.getByText("Arrives the next time you open Firefox.")).toBeInTheDocument();
  });

  it("names the step that failed, shows the error, and offers Try again and a report", async () => {
    const run = deferredConvert();
    const { api, emitProgress } = fakeApi({ convert: run.convert, convertLog: vi.fn(async () => ["line"]) });
    renderWith(api, <Convert />);
    await pickAndConvert();
    act(() => emitProgress({ stage: "converting", fraction: 0.4, message: "" }));
    const message = "Firefox needs a newer converter than Lavaduct can get right now. Try again later.";
    await act(async () => run.reject(new Error(message)));
    expect(screen.getByRole("heading", { name: "Failed while converting for Firefox" })).toBeInTheDocument();
    expect(screen.getByText(message)).toBeInTheDocument();
    expect(await screen.findByRole("button", { name: "Copy log" })).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Report this issue" }));
    await waitFor(() => expect(api.openUrl).toHaveBeenCalledOnce());
    const url = new URL(vi.mocked(api.openUrl).mock.calls[0][0]);
    expect(url.searchParams.get("template")).toBe("conversion-failure.yml");
    expect(url.searchParams.get("error")).toContain(`Lavaduct said: ${message}`);

    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    expect(screen.getByText("Drop extension here")).toBeInTheDocument();
  });

  it("opens the paywall instead of failing when the free conversions are spent", async () => {
    const run = deferredConvert();
    const spent = { ...freePlan, freeLeft: 0, paywallTitle: "You've used your 2 free conversions" };
    const { api } = fakeApi({ convert: run.convert, licenseStatus: vi.fn(async () => spent) });
    renderWith(api, <Convert />);
    await pickAndConvert();
    await act(async () => run.reject(new Error(FREE_LIMIT)));
    expect(await screen.findByRole("dialog")).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "You've used your 2 free conversions" })).toBeInTheDocument();
    expect(screen.queryByText(/Failed/)).toBeNull();
    expect(screen.getByRole("button", { name: "Convert & Install" })).toBeInTheDocument();
  });

  it("shows the free-plan badge and the next removal on the free plan", async () => {
    const soon = new Date(Date.now() + 2.5 * 24 * 3600 * 1000).toISOString();
    const { api } = fakeApi({
      licenseStatus: vi.fn(async () => freePlan),
      installedList: vi.fn(async () => [addon({ removesAt: soon })]),
    });
    renderWith(api, <Convert />);
    expect(await screen.findByText("1 free conversion left")).toBeInTheDocument();
    const notice = await screen.findByRole("button", { name: "Dark Reader will be removed in 3 days. Upgrade to keep it." });
    fireEvent.click(notice);
    expect(screen.getByRole("dialog")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Buy Pro" })).toBeInTheDocument();
  });

  it("shows no badge with a license", async () => {
    const { api } = fakeApi({ licenseStatus: vi.fn(async () => licensed), installedList: vi.fn(async () => [addon()]) });
    renderWith(api, <Convert />);
    expect(await screen.findByText("Version 4.9.96")).toBeInTheDocument();
    expect(screen.queryByText(/free conversion/)).toBeNull();
  });

  it("says the engine is downloading on first launch", async () => {
    const { api } = fakeApi({
      engineStatus: vi.fn(async () => ({ installed: null, latest: "2.0.0", usable: false })),
      engineUpdate: vi.fn(() => new Promise<void>(() => {})),
    });
    renderWith(api, <Convert />);
    expect(await screen.findByText("Getting Lavaduct ready")).toBeInTheDocument();
    expect(screen.getByText("Downloading the converter engine. This happens once.")).toBeInTheDocument();
  });

  it("converts an Add to Firefox click waiting from the store right away", async () => {
    const { api } = fakeApi({ storeRequestTake: vi.fn().mockResolvedValueOnce(storeRequest).mockResolvedValue(null) });
    renderWith(api, <Convert />);
    await waitFor(() => expect(api.convert).toHaveBeenCalledWith(storeRequest.source));
    expect(api.convert).toHaveBeenCalledOnce();
    expect(screen.getByRole("heading", { name: "Downloading from Chrome Web Store" })).toBeInTheDocument();
  });

  it("takes a store click that arrives mid-run only once the run ends", async () => {
    const first = deferredConvert();
    const convert = vi.fn().mockImplementationOnce(first.convert).mockImplementation(() => new Promise<never>(() => {}));
    const take = vi.fn().mockResolvedValue(null);
    const { api, emitStoreRequest } = fakeApi({ convert, storeRequestTake: take });
    renderWith(api, <Convert />);
    await waitFor(() => expect(take).toHaveBeenCalledOnce());
    await pickAndConvert();
    expect(convert).toHaveBeenCalledWith(storeLink);

    take.mockResolvedValueOnce(storeRequest);
    await act(async () => emitStoreRequest());
    expect(take).toHaveBeenCalledOnce();
    expect(convert).toHaveBeenCalledOnce();

    await act(async () => first.reject(new Error("Firefox needs a newer converter than Lavaduct can get right now. Try again later.")));
    await waitFor(() => expect(convert).toHaveBeenLastCalledWith(storeRequest.source));
    expect(take).toHaveBeenCalledTimes(2);
    expect(convert).toHaveBeenCalledTimes(2);
  });

  it("asks for Firefox before converting when there isn't one", async () => {
    const { api } = fakeApi({
      firefoxSetup: vi.fn(async () => ({ installs: [], selected: null, profiles: [], selectedProfile: null })),
    });
    renderWith(api, <Convert />);
    fireEvent.click(chooseButton());
    fireEvent.click(await screen.findByRole("button", { name: "Get Firefox" }));
    expect(api.openUrl).toHaveBeenCalledWith("https://www.mozilla.org/firefox/new/");
    expect(api.convert).not.toHaveBeenCalled();
  });

  it("sends the user to Full Disk Access while macOS keeps Firefox's profiles from Lavaduct", async () => {
    const { api } = fakeApi({
      firefoxSetup: vi.fn(async () => ({ installs: [], selected: null, profiles: [], selectedProfile: null, needsDiskAccess: true })),
    });
    renderWith(api, <Convert />);
    fireEvent.click(await screen.findByRole("button", { name: "Open Full Disk Access" }));
    expect(api.openUrl).toHaveBeenCalledWith("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles");
    expect(screen.getByText(/needs Full Disk Access/)).toBeTruthy();
  });
});
