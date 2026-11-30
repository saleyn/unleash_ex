defmodule Unleash.CompiledFeaturesSwapTest do
  # Not async: recompiles the global Unleash.CompiledFeatures module and
  # changes application env.
  use ExUnit.Case, async: false

  alias Unleash.Feature
  alias Unleash.FeatureCompiler

  # Enough to hit the swap window many times without the old code (~60 errors
  # per recompile before the fix); more readers or recompiles only slow the
  # code purge each load has to do, not find more.
  @recompiles 30
  @readers 4

  setup do
    saved_telemetry = Application.get_env(:unleash, :disable_telemetry)
    saved_metrics = Application.get_env(:unleash, :disable_metrics)
    Application.put_env(:unleash, :disable_metrics, true)

    on_exit(fn ->
      Application.put_env(:unleash, :disable_telemetry, saved_telemetry)
      Application.put_env(:unleash, :disable_metrics, saved_metrics)

      for name <- :persistent_term.get(:unleash_compiled_names, []) do
        :persistent_term.erase({:unleash_feature, name})
      end

      :persistent_term.erase(:unleash_compiled_names)
      :persistent_term.erase(:unleash_features_compiled)
      :code.purge(Unleash.CompiledFeatures)
      :code.delete(Unleash.CompiledFeatures)
    end)

    :ok
  end

  # The telemetry path (disable_telemetry: false) evaluates through
  # Unleash.CompiledFeatures; the fast path does not, but is checked too.
  for disable_telemetry <- [false, true] do
    test "enabled?/3 never raises while compile_all/1 swaps the module (disable_telemetry: #{disable_telemetry})" do
      Application.put_env(:unleash, :disable_telemetry, unquote(disable_telemetry))
      assert_no_errors_during_recompile()
    end
  end

  defp assert_no_errors_during_recompile do
    features = [%Feature{name: "swap_feat", enabled: true, strategies: []}]
    FeatureCompiler.compile_all(features)

    readers =
      for _ <- 1..@readers do
        Task.async(fn -> read_until_stopped(0) end)
      end

    for _ <- 1..@recompiles, do: FeatureCompiler.compile_all(features)

    errors =
      readers
      |> Enum.map(fn task ->
        send(task.pid, :stop)
        Task.await(task, 10_000)
      end)
      |> Enum.sum()

    assert errors == 0
  end

  defp read_until_stopped(errors) do
    receive do
      :stop -> errors
    after
      0 ->
        errors =
          try do
            true = Unleash.enabled?(:swap_feat, %{}, false)
            errors
          rescue
            _ -> errors + 1
          end

        read_until_stopped(errors)
    end
  end
end
