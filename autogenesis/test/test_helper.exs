# A channel reply or message waited for with no timeout of its own gets up to
# 2 s, not ExUnit's 100 ms: on a busy machine a reply took longer and a
# different handful of link_membership_test failed each run (Sep 30 2026). A
# wait returns the moment its message arrives, so only a failing test is
# slower. (refute_receive keeps its own short default.)
ExUnit.start(assert_receive_timeout: 2_000)

# No test reaches the real S3 bucket. Every ExAws call in the suite – share
# cards, uploads, thumbnails, deletes – goes to the in-memory stub, with stub
# credentials, so a run is fast, the same every time and writes nothing to
# storage. A test that asserts on storage installs it again in its own setup,
# which empties it for that test.
Autogenesis.S3Stub.install()

# A test that reached a real model fails the run, naming where the call came
# from (`AI.Provider.model_post/2`, config :live_model_calls).
ExUnit.after_suite(fn _ ->
  case Application.get_env(:autogenesis, :live_model_calls_blocked, []) do
    [] ->
      :ok

    blocked ->
      IO.puts(:stderr, "\n#{length(blocked)} LIVE MODEL CALL(S) BLOCKED – a test reached a real model with no fixture:\n")
      blocked |> Enum.reverse() |> Enum.each(&IO.puts(:stderr, &1 <> "\n"))
      System.at_exit(fn _ -> exit({:shutdown, 1}) end)
  end
end)
