import { fireEvent, screen, waitFor } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { fakeApi, freePlan, licensed, renderWith } from "../test/fakeApi";
import { ActivationSheet, LicensePage } from "./License";

describe("LicensePage", () => {
  it("shows a license: what it unlocks, its tier and the key's tail, and no Buy rows", () => {
    const { api } = fakeApi();
    renderWith(api, <LicensePage license={licensed} installed={2} onLicense={() => {}} />);
    expect(screen.getByText("Firefox is unlimited on this computer.")).toBeInTheDocument();
    expect(screen.getByText("FIREFOX")).toBeInTheDocument();
    expect(screen.getByLabelText("Key ending in 651751")).toHaveTextContent("••••651751");
    expect(screen.queryByRole("button", { name: /^Buy / })).toBeNull();
  });

  it("removes the key after asking, then reloads the status", async () => {
    const { api } = fakeApi({ licenseStatus: vi.fn(async () => freePlan) });
    const onLicense = vi.fn();
    renderWith(api, <LicensePage license={licensed} installed={2} onLicense={onLicense} />);
    fireEvent.click(screen.getByRole("button", { name: "Remove the Firefox license" }));
    expect(screen.getByRole("dialog", { name: "Remove the Firefox license from this computer?" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Remove" }));
    await waitFor(() => expect(onLicense).toHaveBeenCalledWith(freePlan));
    expect(api.licenseDeactivate).toHaveBeenCalledOnce();
  });

  it("on the free plan offers Firefox and Mixed, with the checkout for settings", async () => {
    const { api } = fakeApi();
    renderWith(api, <LicensePage license={freePlan} installed={3} onLicense={() => {}} />);
    expect(screen.getByText(freePlan.summary)).toBeInTheDocument();
    expect(screen.getByText("$19")).toBeInTheDocument();
    expect(screen.getByText("$29")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Buy Mixed" }));
    await waitFor(() => expect(api.openUrl).toHaveBeenCalledWith("https://buy.polar.sh/mixed"));
    expect(api.checkoutUrl).toHaveBeenCalledWith("mixed", "settings", 3);
  });

  it("activates a typed key and keeps it in the field when the server says no", async () => {
    const activate = vi
      .fn()
      .mockRejectedValueOnce(new Error("That key wasn't found. Copy it again from your purchase email."))
      .mockResolvedValueOnce(licensed);
    const { api } = fakeApi({ licenseActivate: activate });
    const onLicense = vi.fn();
    renderWith(api, <LicensePage license={freePlan} installed={0} onLicense={onLicense} />);
    const field = screen.getByLabelText("License key");
    const activateButton = screen.getByRole("button", { name: "Activate" });
    expect(activateButton).toBeDisabled();

    fireEvent.change(field, { target: { value: " ABC " } });
    fireEvent.click(activateButton);
    expect(await screen.findByText("That key wasn't found. Copy it again from your purchase email.")).toBeInTheDocument();
    expect(field).toHaveValue(" ABC ");
    expect(activate).toHaveBeenCalledWith("ABC");
    expect(screen.getByRole("button", { name: "Manage Activations" })).toBeInTheDocument();

    fireEvent.click(activateButton);
    await waitFor(() => expect(onLicense).toHaveBeenCalledWith(licensed));
    expect(field).toHaveValue("");
  });

  it("shows the launch check's problem", () => {
    const { api } = fakeApi();
    renderWith(
      api,
      <LicensePage
        license={{ ...licensed, problem: "Polar couldn't free this key's activation." }}
        installed={0}
        onLicense={() => {}}
      />,
    );
    expect(screen.getByText("Polar couldn't free this key's activation.")).toBeInTheDocument();
  });
});

describe("ActivationSheet", () => {
  it("highlights the licenses that unlock Firefox and buys from the paywall", async () => {
    const { api } = fakeApi();
    renderWith(
      api,
      <ActivationSheet
        open
        highlightFirefox
        license={{ ...freePlan, paywallTitle: "You've used your 2 free conversions" }}
        installed={4}
        onLicense={() => {}}
        onClose={() => {}}
      />,
    );
    expect(screen.getByRole("heading", { name: "You've used your 2 free conversions" })).toBeInTheDocument();
    const buy = screen.getByRole("button", { name: "Buy Firefox" });
    expect(buy).toHaveClass("vd-button--primary");
    fireEvent.click(buy);
    await waitFor(() => expect(api.checkoutUrl).toHaveBeenCalledWith("firefox", "paywall", 4));
  });

  it("closes once a key unlocks Firefox, and on Not Now", async () => {
    const { api } = fakeApi();
    const onClose = vi.fn();
    const onLicense = vi.fn();
    renderWith(
      api,
      <ActivationSheet open highlightFirefox license={freePlan} installed={0} onLicense={onLicense} onClose={onClose} />,
    );
    fireEvent.change(screen.getByLabelText("License key"), { target: { value: "KEY" } });
    fireEvent.click(screen.getByRole("button", { name: "Activate" }));
    await waitFor(() => expect(onClose).toHaveBeenCalledOnce());
    expect(onLicense).toHaveBeenCalledWith(licensed);
    fireEvent.click(screen.getByRole("button", { name: "Not Now" }));
    expect(onClose).toHaveBeenCalledTimes(2);
  });

  it("marks the license already owned as ACTIVE", () => {
    const { api } = fakeApi();
    renderWith(
      api,
      <ActivationSheet open highlightFirefox={false} license={licensed} installed={0} onLicense={() => {}} onClose={() => {}} />,
    );
    expect(screen.getByText("ACTIVE")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Buy Firefox" })).toBeNull();
    expect(screen.getByRole("button", { name: "Buy Mixed" })).toHaveClass("vd-button--tertiary");
  });
});
