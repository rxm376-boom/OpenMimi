defmodule Autogenesis.ModalTriggerParityTest do
  @moduledoc """
  Guard against the drift that shipped a dead "Log Book" button.

  TWO INDEPENDENT FAULTS produced one symptom, and each gets a test here.

  1. CATALOG DRIFT. `_fab` in ast_renderer.dart has always honoured
     `opens_modal` / `closes_modal`, but ComponentReference listed Fab as
     `icon label tone action_id action_payload` only. The catalog is rendered
     into the generation prompt, so a prop the reference omits does not exist
     as far as the model is concerned: it invented an `open_log_modal` action,
     failed the reference check, and spent two fix_code round-trips
     rediscovering a prop the prompt should have handed it. ComponentReference's
     own moduledoc says "when you add a prop to a renderer component, add it
     here too" — nothing enforced it for this prop family.

  2. STORE SPLIT (the actual dead button). AstChrome LIFTS Fab/StickyBar out of
     the page tree and re-renders them in the host's overlay Stack. Both halves
     owned a private EphemeralStore, so the Fab wrote `modal_open#<id>` into the
     chrome store while the Modal read the body store. The trigger helpers were
     centralised; the STORE was not. Hosts now pass one store to both halves —
     asserted below, because the wiring is easy to drop when adding a host.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference

  @renderer Path.expand(
              "../../../autogenesis_frontend/lib/renderer/ast_renderer.dart",
              __DIR__
            )

  @hosts ~w(miniapp_screen guest_event_screen preview_screen)

  if File.exists?(@renderer) do
    @renderer_src Autogenesis.SourceText.read!(@renderer)

    # type => builder method, from the big `case 'Type': return _builder(...)`
    # switch. Tolerates the `chrome ? _fab(context) : ...` shape Fab uses.
    defp builder_for_type do
      Regex.scan(~r/case\s+'([A-Za-z]+)'\s*:\s*return[^;]*?_([a-zA-Z0-9]+)\(/s, @renderer_src)
      |> Map.new(fn [_, type, builder] -> {type, builder} end)
    end

    # Body of one `Widget _name(...)` up to the next `Widget _name(` — good
    # enough to attribute a helper call to the component that makes it.
    defp builder_bodies do
      @renderer_src
      |> String.split(~r/\n  Widget _/)
      |> Enum.reduce(%{}, fn chunk, acc ->
        case Regex.run(~r/^([a-zA-Z0-9]+)\(/, chunk) do
          [_, name] -> Map.put(acc, name, chunk)
          _ -> acc
        end
      end)
    end

    # OWN-NODE ONLY. The distinction matters and a looser test is actively
    # misleading: eleven builders mention these keys, but most are CONTAINERS
    # forwarding the pair off a nested action spec (`a['opens_modal']`,
    # `spec['opens_modal']` — ListRow, DetailView, StickyBar, Toolbar, Menu…).
    # There the prop belongs to the action spec, not the container's own node,
    # and listing it on the component would advertise a prop the renderer never
    # reads there. Only a builder that tests its OWN `node` is a launcher.
    defp own_node_launcher?(body) do
      String.contains?(body, "_hasModalTrigger(node)") or
        String.contains?(body, "_applyModalTriggers(node)") or
        String.contains?(body, "node['opens_modal']")
    end

    test "every component whose renderer honours a modal trigger advertises it" do
      bodies = builder_bodies()

      offenders =
        builder_for_type()
        |> Enum.filter(fn {_type, builder} ->
          bodies |> Map.get(builder, "") |> own_node_launcher?()
        end)
        |> Enum.reject(fn {type, _builder} ->
          props = ComponentReference.props(type)
          "opens_modal" in props and "closes_modal" in props
        end)

      assert offenders == [],
             """
             These components honour opens_modal/closes_modal in ast_renderer.dart
             but do not list them in ComponentReference, so the generation prompt
             never advertises the prop and the model cannot learn it exists:

               #{offenders |> Enum.map(fn {t, b} -> "#{t} (_#{b})" end) |> Enum.join("\n  ")}

             Add the props to that component's row in component_reference.ex.
             """
    end

    test "the modal-trigger helpers are still centralised" do
      # If these helpers are ever inlined per-component, the test above stops
      # detecting anything and this whole class of drift goes quiet.
      assert @renderer_src =~ "bool _hasModalTrigger(",
             "the shared modal-trigger predicate is gone — the parity test above is now blind"

      assert @renderer_src =~ "void _applyModalTriggers(",
             "the shared modal-trigger applier is gone — the parity test above is now blind"
    end

    test "AstRenderer and AstChrome both accept an injected ephemeral store" do
      assert @renderer_src =~ ~r/final EphemeralStore\? ephemeral;/,
             "the shared-store parameter is missing from the renderer"

      # Both halves must PREFER the injected store over their private fallback.
      matches =
        Regex.scan(
          ~r/EphemeralStore get _ephemeral => widget\.ephemeral \?\? _ownedEphemeral;/,
          @renderer_src
        )

      assert length(matches) == 2,
             """
             Expected BOTH _AstRendererState and _AstChromeState to resolve their
             store as `widget.ephemeral ?? _ownedEphemeral`, found #{length(matches)}.
             If either half goes back to owning its store unconditionally, a pinned
             Fab's opens_modal silently stops reaching the body's Modal.
             """
    end

    test "a store is never disposed by a half that does not own it" do
      # Disposing an INJECTED store would tear it out from under the other half.
      refute @renderer_src =~ ~r/\n\s*_ephemeral\.dispose\(\);/,
             "dispose must target _ownedEphemeral, never the resolved (possibly injected) store"
    end
  end

  for host <- @hosts do
    @host_path Path.expand("../../../autogenesis_frontend/lib/ui/#{host}.dart", __DIR__)
    @host_name host

    if File.exists?(@host_path) do
      @host_src Autogenesis.SourceText.read!(@host_path)

      test "#{host} passes one shared ephemeral store to both render halves" do
        # Every host that mounts AstChrome also mounts a body AstRenderer; the
        # two are siblings in a Stack and must share a tier.
        if String.contains?(@host_src, "AstChrome(") do
          assert @host_src =~ "final EphemeralStore _screenEphemeral = EphemeralStore();",
                 "#{@host_name} mounts AstChrome but owns no shared store"

          assert @host_src =~ "_screenEphemeral.dispose();",
                 "#{@host_name} owns a store but never disposes it"

          # The store has to reach BOTH halves: at least two pass-throughs.
          passes = Regex.scan(~r/ephemeral:\s*_screenEphemeral,/, @host_src)

          assert length(passes) >= 2,
                 """
                 #{@host_name} passes the shared store to #{length(passes)} render half/halves.
                 Both the body AstRenderer and the AstChrome need it, or a pinned
                 Fab's "opens_modal" cannot reach a Modal in the body.
                 """
        end
      end
    end
  end
end
