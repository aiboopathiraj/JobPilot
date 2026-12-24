
import subprocess
import json
from urllib.parse import urlparse

from dotenv import load_dotenv

from langchain.agents import create_agent
from langchain_core.tools import tool
from langchain_core.messages import HumanMessage

from langchain_groq import ChatGroq
from langchain_google_genai import ChatGoogleGenerativeAI

from langgraph.checkpoint.memory import InMemorySaver


load_dotenv()


# ==========================================
# 1. LLM CONFIGURATION
# ==========================================

groq_llm = ChatGroq(
    model="openai/gpt-oss-20b",
    temperature=0.2
)

gemini_llm = ChatGoogleGenerativeAI(
    model="gemini-3.5-flash",
    temperature=0.2
)


class FallbackLLM:

    def __init__(self):
        self.primary = groq_llm
        self.fallback = gemini_llm

    def get_llm(self):
        return self.primary.with_fallbacks(
            [self.fallback]
        )


# ==========================================
# 2. EGO LITE BROWSER TOOLS
# ==========================================

browser_space_id = None


@tool
def ego_navigate(url: str) -> str:
    """
    Navigate to a website using Ego Lite browser
    and extract its visible page content.
    """

    global browser_space_id

    parsed = urlparse(url)

    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return "Invalid URL."

    space = (
        str(browser_space_id)
        if browser_space_id
        else json.dumps("Flight Booking Agent")
    )

    js_code = f"""
    const task = await taskSpace({space});
    const page = task.page("p1");

    await page.goto({json.dumps(url)});

    const result = {{
        spaceId: task.spaceId,
        url: await page.url(),
        title: await page.title(),
        snapshot: await page.snapshot()
    }};

    console.log(JSON.stringify(result));
    """

    try:

        result = subprocess.run(
            ["ego-browser", "nodejs", "-e", js_code],
            capture_output=True,
            text=True,
            timeout=60,
            check=True
        )

        output = json.loads(
            result.stdout.strip().splitlines()[-1]
        )

        browser_space_id = output["spaceId"]

        return json.dumps(output, indent=2)

    except subprocess.TimeoutExpired:
        return "Browser operation timed out."

    except subprocess.CalledProcessError as error:
        return f"Browser error: {error.stderr}"

    except (json.JSONDecodeError, IndexError, KeyError) as error:
        return f"Browser response error: {error}"


browser_tools = [
    ego_navigate
]


# ==========================================
# 3. AGENT CONFIGURATION
# ==========================================

checkpointer = InMemorySaver()


def create_next_agent(
    system_prompt: str,
    tools: list
):

    fallback_llm = FallbackLLM()

    agent = create_agent(
        model=fallback_llm.get_llm(),
        system_prompt=system_prompt,
        tools=tools,
        checkpointer=checkpointer
    )

    return agent


# ==========================================
# 4. FLIGHT BOOKING AGENT
# ==========================================

flight_booking_prompt = """
You are a Flight Booking Research Agent.

Your responsibilities:

1. Search flight information using browser tools.
2. Navigate to relevant flight websites.
3. Extract available flight information.
4. Compare airline options and prices.
5. Present departure and arrival details.
6. Ask the user for missing information.

Rules:

- Never invent flight prices or availability.
- Use browser tools to retrieve information.
- Clearly mention when information cannot be verified.
- Do not make payments or confirm bookings.
- Always obtain explicit user approval before
  any consequential booking action.
"""

flight_booking_agent = create_next_agent(
    system_prompt=flight_booking_prompt,
    tools=browser_tools
)


# ==========================================
# 5. EXECUTION
# ==========================================

if __name__ == "__main__":

    print("\nFlight Booking Agent Started!\n")

    response = flight_booking_agent.invoke(
        {
            "messages": [
                HumanMessage(
                    content=(
                        "Search flights from Chennai to Tokyo "
                        "for tonight. Find available options "
                        "and compare prices."
                    )
                )
            ]
        },
        config={
            "configurable": {
                "thread_id": "flight-session-1"
            }
        }
    )

    print("\n========== AGENT RESPONSE ==========\n")

    print(response["messages"][-1].content)
