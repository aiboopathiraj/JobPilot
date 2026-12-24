from prompt_toolkit import PromptSession
from prompt_toolkit.history import FileHistory
from prompt_toolkit.completion import WordCompleter
from prompt_toolkit.styles import Style


from Agent_Workflow.test import flight_booking_agent

prompt_session = PromptSession(
    history=FileHistory(".history"),
    completer=WordCompleter(
        [
            "/tools",
            "/search",
            "/quit",
            "/exit"
        ]
    ),
)

from rich.console import Console
from rich.panel import Panel
from rich.syntax import Syntax
from rich.text import Text


while True:

    res = prompt_session.prompt(
        "agent > "
    )

    console = Console()
    
    if res == "/quit" or res == "/exit":
        break

    console.print(
        Panel(f"Res : {res}")
    )
    
    