// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IERC20 {
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address owner, address recipient, uint256 amount) external returns (bool);
}

/// @notice Fixed-supply test token for the two mock apps.
contract DemoToken is IERC20 {
    error InsufficientAllowance();
    error InsufficientBalance();
    error ZeroRecipient();

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    string public constant name = "RevokeCascade Demo Token";
    string public constant symbol = "RCD";
    uint8 public constant decimals = 18;
    uint256 public immutable totalSupply;
    mapping(address owner => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;

    constructor(uint256 supply) {
        totalSupply = supply;
        balanceOf[msg.sender] = supply;
        emit Transfer(address(0), msg.sender, supply);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address recipient, uint256 amount) external returns (bool) {
        _transfer(msg.sender, recipient, amount);
        return true;
    }

    function transferFrom(address owner, address recipient, uint256 amount) external returns (bool) {
        uint256 approved = allowance[owner][msg.sender];
        if (approved < amount) revert InsufficientAllowance();
        allowance[owner][msg.sender] = approved - amount;
        _transfer(owner, recipient, amount);
        return true;
    }

    function _transfer(address owner, address recipient, uint256 amount) private {
        if (recipient == address(0)) revert ZeroRecipient();
        uint256 balance = balanceOf[owner];
        if (balance < amount) revert InsufficientBalance();
        balanceOf[owner] = balance - amount;
        balanceOf[recipient] += amount;
        emit Transfer(owner, recipient, amount);
    }
}
