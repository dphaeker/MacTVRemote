"""Errors that are safe to show in the app."""


class HelperError(Exception):
    """An error with a stable code and a message written for the user."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
