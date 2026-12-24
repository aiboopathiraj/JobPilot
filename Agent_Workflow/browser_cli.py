
import json
import shlex

from prompt_toolkit import PromptSession
from prompt_toolkit.history import FileHistory
from prompt_toolkit.completion import WordCompleter
from prompt_toolkit.styles import Style

from rich.console import Console
from rich.panel import Panel
from rich.table import Table
from rich.text import Text
from rich.syntax import Syntax
from rich.status import Status
from rich import box

from browser_tool import ego_browser


# =====================================
# CONFIGURATION
# =====================================

console = Console()

COMMANDS = [
    "/open",
    "/search",
    "/snapshot",
    "/info",
    "/js",
    "/help",
    "/exit",
    "/clear",
]

style = Style.from_dict({
    "prompt": "ansicyan bold",
})


# =====================================
# PROMPT TOOLKIT
# =====================================

session = PromptSession(
    history=FileHistory(".browser_history"),
    completer=WordCompleter(
        COMMANDS,
        ignore_case=True,
    ),
    complete_while_typing=True,
    style=style,
)


# =====================================
# RICH UI
# =====================================

def show_banner():

    console.print()

    console.print(
        Panel(
            "[bold cyan]EGO BROWSER AGENT[/bold cyan]\n"
            "[dim]Interactive Browser Automation CLI[/dim]\n\n"
            "[green]●[/green] Browser agent ready\n"
            "[dim]Powered by Ego Lite + LangChain[/dim]",
            title="Agent Workflow",
            border_style="cyan",
            box=box.ROUNDED,
            padding=(1, 3),
        )
    )


def show_help():

    table = Table(
        title="Available Commands",
        box=box.ROUNDED,
        border_style="cyan",
    )

    table.add_column("Command", style="cyan")
    table.add_column("Description", style="white")

    commands = [
        ("/open URL", "Open a website"),
        ("/search QUERY", "Search Google"),
        ("/snapshot", "Extract current page content"),
        ("/info", "Get current page information"),
        ("/js CODE", "Execute browser JavaScript"),
        ("/clear", "Clear terminal"),
        ("/help", "Show commands"),
        ("/exit", "Exit CLI"),
    ]

    for command, description in commands:
        table.add_row(command, description)

    console.print(table)


# =====================================
# BROWSER RESULT RENDERER
# =====================================

def render_result(result):

    if isinstance(result, str):
        console.print(
            Panel(
                result,
                title="Browser Response",
                border_style="yellow",
            )
        )
        return

    if not isinstance(result, dict):
        console.print(repr(result))
        return

    if "result" not in result:
        console.print(
            Panel(
                json.dumps(result, indent=2, ensure_ascii=False),
                title="Browser Response",
                border_style="yellow",
            )
        )
        return

    data = result["result"]

    if data is None:
        console.print("[yellow]No result returned.[/yellow]")
        return

    if isinstance(data, dict):

        if "page" in data:

            page = data["page"]

            table = Table(
                title="Page Information",
                box=box.ROUNDED,
                border_style="green",
            )

            table.add_column("Property", style="cyan")
            table.add_column("Value", style="white")

            for key, value in page.items():
                table.add_row(str(key), str(value))

            console.print(table)

        if "content" in data:

            content = data["content"]

            console.print(
                Panel(
                    Text(str(content)),
                    title="Page Snapshot",
                    border_style="green",
                    padding=(1, 2),
                )
            )

        if "page" not in data and "content" not in data:
            console.print_json(
                data=json.dumps(data, ensure_ascii=False)
            )

    elif isinstance(data, str):

        console.print(
            Panel(
                data,
                title="Browser Result",
                border_style="green",
            )
        )

    else:
        console.print_json(
            data=json.dumps(data, ensure_ascii=False)
        )


# =====================================
# BROWSER EXECUTION
# =====================================

def execute_browser(url="", js_code=""):

    try:

        with console.status(
            "[bold cyan]Executing browser action...",
            spinner="dots",
        ):

            response = ego_browser.invoke({
                "url": url,
                "js_code": js_code,
            })

        render_result(response)

    except Exception as error:

        console.print(
            Panel(
                str(error),
                title="Browser Error",
                border_style="red",
            )
        )


# =====================================
# COMMAND HANDLER
# =====================================

def handle_command(user_input):

    if not user_input.strip():
        return True

    parts = shlex.split(user_input)

    command = parts[0].lower()
    argument = " ".join(parts[1:])

    # OPEN WEBSITE
    if command == "/open":

        if not argument:
            console.print("[yellow]Usage: /open https://google.com[/yellow]")
            return True

        execute_browser(
            url=argument,
            js_code="""
                return {
                    page: await pageInfo(),
                    content: await snapshotText()
                };
            """
        )

    # SEARCH GOOGLE
    elif command == "/search":

        if not argument:
            console.print("[yellow]Usage: /search LangGraph agents[/yellow]")
            return True

        query = json.dumps(argument)

        execute_browser(
            url="https://google.com",
            js_code=f"""
                await fillInput(
                    'textarea[name="q"]',
                    {query}
                );

                await pressKey("Enter");

                await new Promise(
                    resolve => setTimeout(resolve, 3000)
                );

                return {{
                    page: await pageInfo(),
                    content: await snapshotText()
                }};
            """
        )

    # PAGE SNAPSHOT
    elif command == "/snapshot":

        execute_browser(
            js_code="""
                return await snapshotText();
            """
        )

    # PAGE INFO
    elif command == "/info":

        execute_browser(
            js_code="""
                return await pageInfo();
            """
        )

    # CUSTOM JAVASCRIPT
    elif command == "/js":

        if not argument:
            console.print(
                "[yellow]Usage: /js return await pageInfo();[/yellow]"
            )
            return True

        execute_browser(js_code=argument)

    # HELP
    elif command == "/help":

        show_help()

    # CLEAR
    elif command == "/clear":

        console.clear()
        show_banner()

    # EXIT
    elif command in ("/exit", "/quit"):

        console.print("[cyan]Goodbye![/cyan]")
        return False

    else:

        console.print(
            f"[red]Unknown command: {command}[/red]"
        )
        console.print("[dim]Type /help for available commands.[/dim]")

    return True


# =====================================
# MAIN CLI LOOP
# =====================================

def main():

    show_banner()
    show_help()

    while True:

        try:

            user_input = session.prompt(
                [("class:prompt", "ego"), ("", " > ")]
            )

            if not handle_command(user_input):
                break

        except KeyboardInterrupt:
            console.print("\n[yellow]Use /exit to quit.[/yellow]")

        except EOFError:
            break


if __name__ == "__main__":
    main()
