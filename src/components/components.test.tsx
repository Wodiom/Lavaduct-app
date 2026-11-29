import { act, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { Badge, Button, Card, DropCard, ProgressBar, Row, Sheet, TextField, Toggle } from ".";

describe("Button", () => {
  it("defaults to a tertiary, non-submitting button", () => {
    render(<Button>Check</Button>);
    const button = screen.getByRole("button", { name: "Check" });
    expect(button).toHaveClass("vd-button", "vd-button--tertiary");
    expect(button).toHaveAttribute("type", "button");
  });

  it("renders the primary pill and forwards clicks", () => {
    const onClick = vi.fn();
    render(
      <Button variant="primary" onClick={onClick}>
        Convert
      </Button>,
    );
    const button = screen.getByRole("button", { name: "Convert" });
    expect(button).toHaveClass("vd-button--primary");
    fireEvent.click(button);
    expect(onClick).toHaveBeenCalledOnce();
  });
});

describe("Card and DropCard", () => {
  it("titles a card when asked", () => {
    render(
      <Card glass title="Firefox agent">
        body
      </Card>,
    );
    expect(screen.getByRole("heading", { name: "Firefox agent" })).toBeInTheDocument();
    expect(screen.getByText("body").closest(".vd-card")).toHaveClass("vd-card--glass");
  });

  it("shows the drop glyph only when empty, and marks a drag target", () => {
    const { container, rerender } = render(<DropCard empty title="Drop" />);
    expect(container.querySelector(".vd-drop-glyph")).not.toBeNull();
    rerender(<DropCard empty active title="Drop" />);
    expect(container.querySelector(".vd-drop-card")).toHaveClass("vd-drop-card--active");
    expect(container.querySelector(".vd-drop-glyph")).toHaveClass("vd-drop-glyph--active");
    rerender(<DropCard title="uBlock Origin" />);
    expect(container.querySelector(".vd-drop-glyph")).toBeNull();
  });
});

describe("Row", () => {
  it("is a button with a chevron when clickable in a list", () => {
    const onClick = vi.fn();
    const { container } = render(<Row variant="list" title="uBlock Origin" subtitle="Today" onClick={onClick} />);
    fireEvent.click(screen.getByRole("button", { name: /uBlock Origin/ }));
    expect(onClick).toHaveBeenCalledOnce();
    expect(container.querySelector(".vd-row__chevron")).not.toBeNull();
  });

  it("is static with an accent edge when highlighted", () => {
    const { container } = render(<Row title="Firefox" highlighted trailing={<Badge>ACTIVE</Badge>} />);
    expect(screen.queryByRole("button")).toBeNull();
    expect(container.querySelector(".vd-row")).toHaveClass("vd-row--card", "vd-row--highlighted");
  });
});

describe("TextField", () => {
  it("marks an invalid value for assistive tech", () => {
    render(<TextField aria-label="Key" invalid defaultValue="x" />);
    expect(screen.getByRole("textbox", { name: "Key" })).toHaveAttribute("aria-invalid", "true");
  });
});

describe("Badge", () => {
  it("uses the tone's fill and optional status glyph", () => {
    const { container } = render(
      <Badge tone="red" icon>
        Failed
      </Badge>,
    );
    expect(container.querySelector(".vd-badge")).toHaveClass("vd-badge--red", "vd-badge--icon");
    expect(container.querySelector("svg")).not.toBeNull();
  });
});

describe("Toggle", () => {
  it("is a switch that reports the flipped value", () => {
    const onChange = vi.fn();
    render(
      <Toggle checked={false} onChange={onChange}>
        Auto-update
      </Toggle>,
    );
    const toggle = screen.getByRole("switch", { name: "Auto-update" });
    expect(toggle).toHaveAttribute("aria-checked", "false");
    fireEvent.click(toggle);
    expect(onChange).toHaveBeenCalledWith(true);
  });
});

describe("Sheet", () => {
  it("renders a labelled modal dialog only while open, and closes on Escape", () => {
    const onClose = vi.fn();
    const { rerender } = render(
      <Sheet open={false} onClose={onClose} title="Choose a license">
        body
      </Sheet>,
    );
    expect(screen.queryByRole("dialog")).toBeNull();
    rerender(
      <Sheet open onClose={onClose} title="Choose a license">
        body
      </Sheet>,
    );
    const dialog = screen.getByRole("dialog", { name: "Choose a license" });
    expect(dialog).toHaveAttribute("aria-modal", "true");
    expect(dialog).toHaveFocus();
    fireEvent.keyDown(document, { key: "Escape" });
    expect(onClose).toHaveBeenCalledOnce();
  });
});

describe("ProgressBar", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it("finishes to 100% and calls onComplete exactly once", () => {
    const onComplete = vi.fn();
    render(<ProgressBar fraction={0.4} finishing onComplete={onComplete} />);
    act(() => vi.advanceTimersByTime(5000));
    expect(screen.getByRole("progressbar")).toHaveAttribute("aria-valuenow", "100");
    expect(onComplete).toHaveBeenCalledOnce();
  });

  it("shows Cancel on hover and cancels on click", () => {
    const onCancel = vi.fn();
    render(<ProgressBar fraction={0.4} onCancel={onCancel} />);
    const bar = screen.getByRole("progressbar");
    expect(screen.queryByText("Cancel")).toBeNull();
    fireEvent.pointerEnter(bar);
    expect(screen.getByText("Cancel")).toBeInTheDocument();
    fireEvent.click(bar);
    expect(onCancel).toHaveBeenCalledOnce();
  });

  it("can't be cancelled while finishing", () => {
    const onCancel = vi.fn();
    render(<ProgressBar fraction={0.4} finishing onCancel={onCancel} />);
    const bar = screen.getByRole("progressbar");
    fireEvent.pointerEnter(bar);
    fireEvent.click(bar);
    expect(screen.queryByText("Cancel")).toBeNull();
    expect(onCancel).not.toHaveBeenCalled();
  });
});
