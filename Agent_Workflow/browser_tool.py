
import subprocess
import json
from urllib.parse import urlparse

from langchain_core.tools import tool


SPACE_NAME = "flight-booking-agent"


@tool
def ego_browser(
    js_code: str = "",
    url: str = ""
) -> str:
    """Control Ego Lite browser."""

    # 1. Validate URL
    if url:
        parsed = urlparse(url)

        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            return "Invalid URL. Only HTTP and HTTPS URLs are allowed."

    # 2. Default action
    if not js_code.strip():
        js_code = "return await snapshotText();"

    # 3. Build Ego Lite script
    script = f"""
    const task = await useOrCreateTaskSpace(
        {json.dumps(SPACE_NAME)}
    );

    const targetUrl = {json.dumps(url)};

    try {{

        if (targetUrl) {{
            await openOrReuseTab(
                targetUrl,
                {{ wait: true, timeout: 20 }}
            );
        }}

        const agentResult = await (async () => {{
            {js_code}
        }})();

        cliLog("__EGO_RESULT__" + JSON.stringify({{
            taskId: task.id,
            result: agentResult ?? null
        }}));

    }} catch (error) {{

        cliLog("__EGO_ERROR__" + (error.stack || error.message));

    }}
    """

    # 4. Execute
    try:
        process = subprocess.run(
            ["ego-browser", "nodejs"],
            input=script,
            capture_output=True,
            text=True,
            timeout=90
        )

        # IMPORTANT: cliLog output is on STDERR
        output = "\n".join([
            process.stdout or "",
            process.stderr or ""
        ])

        if process.returncode != 0:
            return f"Ego runtime failed:\n{output}"

        # 5. Extract structured response
        for line in reversed(output.splitlines()):

            line = line.strip()

            if line.startswith("__EGO_RESULT__"):
                raw = line[len("__EGO_RESULT__"):]

                try:
                    return json.loads(raw)

                except json.JSONDecodeError:
                    return f"Invalid JSON response: {raw}"

            if line.startswith("__EGO_ERROR__"):
                return "Browser error: " + line[len("__EGO_ERROR__"):]

        return f"No structured result received:\n{output}"

    except subprocess.TimeoutExpired:
        return "Ego Lite browser execution timed out."

    except FileNotFoundError:
        return "Ego Lite executable not found. Check your installation and PATH."

    except Exception as error:
        return f"Browser tool error: {str(error)}"


browser_tools = [ego_browser]


# ==================================
# DIRECT TEST
# ==================================

if __name__ == "__main__":

    response = ego_browser.invoke({
        "url": "https://google.com",
        "js_code": """
            const info = await pageInfo();
            const snapshot = await snapshotText();

            return {
                page: info,
                content: snapshot
            };
        """
    })

    print("\\nFINAL RESPONSE:")
    print(json.dumps(response, indent=2, ensure_ascii=False))
    
    response = ego_browser.invoke({
    "url": "https://google.com",
    "js_code": """
        await fillInput(
            'textarea[name="q"]',
            'LangGraph multi agent architecture'
        );

        await pressKey("Enter");

        await new Promise(resolve => setTimeout(resolve, 3000));

        return {
            page: await pageInfo(),
            content: await snapshotText()
        };
    """})
    print(response)
