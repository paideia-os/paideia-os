# Framebuffer console and the framebuffer's one drawer

**Status:** Landed — paideia-os#2891 (`src/kernel/core/drivers/fb_owner.pdx`).

The text console (`core/drivers/fb_console.pdx`) draws only the cells whose text changed since the last flush.
That is correct only while nothing else writes its pixels or changes the display's mode. So the framebuffer has
one drawer at a time, named by `_fb_owner`. The console is the default drawer.

## Drawers

| Token | Who | Gives it back |
|---|---|---|
| `FB_OWNER_CONSOLE` | the text console | never; it is the default |
| `FB_OWNER_KERNEL` | a kernel path that draws or changes the mode: the r113 scanout and composite witnesses, `bochs_stdvga_modeset` | `fb_release` before it returns |
| `FB_OWNER_ROW` + row | the KIND_FRAMEBUFFER row whose mapping was handed out | `FB_OP_RELEASE` (cap_invoke), revoking the row, or `fb_table_reset` |

- `fb_claim` moves the owner, then the console lets go (`fb_console_yield`): it waits for runs being painted and
  forgets its pixels. While another drawer holds the framebuffer the console keeps its text current and draws nothing. A second drawer is refused: `fb_claim` answers 0,
  `fb_row_map` `FB_ROW_BUSY`, `sys_framebuffer_map` `-EBUSY`.
- `fb_release` gives it back and redraws every cell.
- A drawer that changes the mode of the GOP display calls `gop_fb_remode` before it releases. The kernel's copy of
  the geometry (`_gop_fb_*`) then holds the new mode, so row 0 (`lfb_populate`), `composite_plan` and `screenshot`
  see it, and the console starts afresh in it, keeping only the whole rows that fit in the mapping. The Bochs mode
  change does this when its BAR0 is the GOP framebuffer (`_gop_fb_base_pa`), as under OVMF.
- `fb_console_on_panic` takes the framebuffer back with a plain store, without a lock, and redraws. The holder may be
  what failed. Its later `fb_release` finds the framebuffer gone and does nothing.

**Runs in flight.** The console paints a run of at most `FB_RUN_MAX` cells after it has counted itself in
`_fbc_painting` and read the owner. A claimer sets the owner, then waits for the count to drain. Each side's locked
write comes before its read, so a run is either finished or never begun when the claim returns. The flush never waits.
The claim waits at most `FB_YIELD_WAIT_MS`, then logs that the painter is stuck and goes on. The panic path does not
wait.

**`sys_framebuffer_map`.** A caller that maps the framebuffer holds it until it releases the row. Until then the
console draws nothing. The compositor is the eventual owner: it takes the console's LFB (`design/graphics/r102-user-plan.md`
§7.1.1). Only a panic overrides it, as the recovery-console reservation requires (`design/graphics/authority-boundary.md` §5).

## Where a mapping can come from

Every framebuffer VA comes from `fb_map_lfb` and is kept in one of three records: the console's
`_fb_console_ctx`, the Bochs record `_bochs_stdvga_devices`, or a framebuffer row. A row's VA leaves
`kind_framebuffer.pdx` only through `fb_row_map`, which claims the framebuffer for the row. Its callers are
`sys_framebuffer_map`, `FB_OP_QUERY_VA` and `fb_flush_via_backend`. `tools/gates/rules/confine.tsv` `[fb-one-drawer]`
lists every object that may read one of these records. A copy of the address therefore cannot reach an object nobody
reviewed. `opcodes.tsv` `[fb-write-only]` keeps reads, including reads through a copied register, out of the
console's drawing loop.

## Open

- The ring-3 holder gets a kernel VA until the mmap path maps the LFB into its own address space. Task death does not
  yet revoke its rows, so a crashed holder keeps the screen until a panic.
- The r103 virtio-gpu witness moves the scanout to its own resource with `SET_SCANOUT` without claiming. The Iris Xe
  boot modeset is a scaffold. It must claim once it programs the display.
