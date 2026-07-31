from IPython.core.interactiveshell import InteractiveShell


def test_embedded_ipython_executes_in_a_persistent_namespace() -> None:
    shell = InteractiveShell()

    assignment = shell.run_cell("answer = 6 * 7", store_history=False)
    result = shell.run_cell("answer", store_history=False)

    assert assignment.success
    assert result.success
    assert result.result == 42
