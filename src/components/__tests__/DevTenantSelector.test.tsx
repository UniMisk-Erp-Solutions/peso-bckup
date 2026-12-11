import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { DevTenantSelector } from "@/components/DevTenantSelector";

const rpc = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...args: unknown[]) => rpc(...args) },
}));
vi.mock("@/lib/devTenantOverride", () => ({
  isLocalDevHost: () => true,
  setStoredDevTenantSubdomain: vi.fn(),
}));
vi.mock("@/lib/tenantContext", () => ({ getDevTenantSubdomainOverride: () => null }));

describe("DevTenantSelector", () => {
  beforeEach(() => rpc.mockReset());

  it("offers manual entry, without an error, when the server keeps the list private", async () => {
    rpc.mockResolvedValue({
      data: null,
      error: { code: "42501", message: "permission denied for function list_organizations_for_dev_login" },
    });
    render(<DevTenantSelector />);
    expect(await screen.findByText(/keeps its organization list private/i)).toBeInTheDocument();
    expect(screen.getByLabelText(/type tenant label manually/i)).toBeInTheDocument();
    expect(screen.queryByText(/migration/i)).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /refresh list/i })).not.toBeInTheDocument();
  });

  it("still reports other failures", async () => {
    rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "server exploded" } });
    render(<DevTenantSelector />);
    expect(await screen.findByText("server exploded")).toBeInTheDocument();
  });
});
