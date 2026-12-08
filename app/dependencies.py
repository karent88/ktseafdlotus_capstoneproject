from fastapi import Request

from app.repositories.users_repository import find_user


def current_user(request: Request) -> dict | None:
    user_id = request.session.get("user_id")
    if not user_id:
        return None
    try:
        user = find_user(user_id)
    except Exception:
        return None
    if not user or not isinstance(user.get("user_role"), str) or not user["user_role"].strip():
        request.session.clear()
        return None
    return {"user_id": user.get("user_id"), "role": user["user_role"].strip()}
